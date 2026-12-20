import CryptoKit
import Darwin
import Foundation
import IrodoriModelFiles

public struct IrodoriV5InstalledModel: Sendable {
    public let directory: URL
    public let variant: IrodoriV5ModelVariant
    public let bundleVersion: String
    public let downloadBytes: UInt64
}

private extension IrodoriV5InstalledModel {
    init(pack: IrodoriV5InstalledPack, variant: IrodoriV5ModelVariant) {
        self.init(directory: pack.directory, variant: variant,
                  bundleVersion: pack.bundleVersion, downloadBytes: pack.downloadBytes)
    }
}

public struct IrodoriV5InstalledPack: Sendable {
    public let directory: URL
    public let variant: IrodoriV5ModelKind
    public let bundleVersion: String
    public let downloadBytes: UInt64
}

/// Manages only the model copies downloaded into this store's directory.
public actor IrodoriV5ModelStore {
    /// Storage estimates for an explicit download. These values overlap and must not be added.
    public struct StorageCapacity: Sendable {
        public let availableBytes: UInt64?
        public let importantUsageBytes: UInt64?

        /// Use the OS estimate for user-requested writes, including a valid zero.
        public var downloadBytesAvailable: UInt64? { importantUsageBytes ?? availableBytes }

        init(available: Int?, important: Int64?) {
            availableBytes = available.flatMap { UInt64(exactly: $0) }
            importantUsageBytes = important.flatMap { UInt64(exactly: $0) }
        }

        func check(required: UInt64) throws {
            if let available = downloadBytesAvailable, required > available {
                throw IrodoriV5DownloadError.insufficientSpace(required: required, available: available)
            }
        }
    }

    /// Query an existing location on the destination volume. A missing estimate
    /// leaves the final decision to the filesystem. Call off the UI thread.
    public nonisolated static func storageCapacity(at directory: URL) -> StorageCapacity {
        var url = directory
        url.removeAllCachedResourceValues()
        let important = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage
        let free = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
        return StorageCapacity(available: free, important: important)
    }

    private struct Receipt: Codable {
        let variant: IrodoriV5ModelKind
        let bundleVersion: String
        let downloadBytes: UInt64
    }

    public nonisolated let directory: URL
    private var installing = false
    private let files = FileManager.default
    private let session: URLSession

    public init(directory: URL) {
        self.directory = directory.standardizedFileURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 8 * 60 * 60
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration)
    }

    deinit { session.invalidateAndCancel() }

    public nonisolated func location(for variant: IrodoriV5ModelKind) -> URL {
        directory.appendingPathComponent(variant.localFolder, isDirectory: true)
    }

    private nonisolated func staging(for variant: IrodoriV5ModelKind) -> URL {
        directory.appendingPathComponent(".\(variant.rawValue)-download", isDirectory: true)
    }

    public nonisolated func partialBytes(for variant: IrodoriV5ModelKind) -> UInt64 {
        IrodoriV5ModelBundle.installedBytes(at: staging(for: variant))
    }

    /// A downloaded copy may coexist with a manually placed model elsewhere.
    public nonisolated func installed(_ variant: IrodoriV5ModelKind) -> IrodoriV5InstalledPack? {
        guard let folder = try? ModelFiles.safeURL(variant.localFolder, under: directory),
              let receipt = try? Self.receipt(in: folder), receipt.variant == variant,
              (try? IrodoriV5ModelBundle.kind(at: folder)) == variant else { return nil }
        return IrodoriV5InstalledPack(directory: URL(fileURLWithPath: folder.path, isDirectory: true), variant: variant,
                                      bundleVersion: receipt.bundleVersion, downloadBytes: receipt.downloadBytes)
    }

    // Preserve the v0.3.1 entry points and return types for Small MF.
    public nonisolated func location(for variant: IrodoriV5ModelVariant) -> URL {
        location(for: IrodoriV5ModelKind(variant))
    }

    public nonisolated func partialBytes(for variant: IrodoriV5ModelVariant) -> UInt64 {
        partialBytes(for: IrodoriV5ModelKind(variant))
    }

    public nonisolated func installed(_ variant: IrodoriV5ModelVariant) -> IrodoriV5InstalledModel? {
        installed(IrodoriV5ModelKind(variant)).map { IrodoriV5InstalledModel(pack: $0, variant: variant) }
    }

    public func remove(_ variant: IrodoriV5ModelVariant) throws {
        try remove(IrodoriV5ModelKind(variant))
    }

    public func discardPartial(_ variant: IrodoriV5ModelVariant) throws {
        try discardPartial(IrodoriV5ModelKind(variant))
    }

    @discardableResult
    public func install(_ variant: IrodoriV5ModelVariant, from source: IrodoriV5ModelSource = .preview,
                        progress: @escaping @Sendable (IrodoriV5DownloadProgress) -> Void = { _ in }) async throws -> IrodoriV5InstalledModel {
        let pack = try await install(IrodoriV5ModelKind(variant), from: source, progress: progress)
        return IrodoriV5InstalledModel(pack: pack, variant: variant)
    }

    /// Downloads and verifies each file. A retry reuses completed files from the same release.
    @discardableResult
    public func install(_ variant: IrodoriV5ModelKind, from source: IrodoriV5ModelSource? = nil,
                        reusing localINT8: URL? = nil,
                        progress: @escaping @Sendable (IrodoriV5DownloadProgress) -> Void = { _ in }) async throws -> IrodoriV5InstalledPack {
        guard !installing else { throw IrodoriV5DownloadError.busy }
        let lock = try lockStore()
        defer { close(lock) }
        installing = true
        defer { installing = false }
        if let existing = installed(variant) { return existing }
        let destination = try ModelFiles.safeURL(variant.localFolder, under: directory)
        guard !files.fileExists(atPath: destination.path) else { throw IrodoriV5DownloadError.occupied }

        let resolved = source ?? (variant == .pdd2 ? .pdd2 : .preview)
        let remote = resolved.resolveRoot.appendingPathComponent(variant.rawValue, isDirectory: true)
        let indexURL = remote.appendingPathComponent("distribution.json")
        let (index, response) = try await session.data(from: indexURL)
        try Self.requireOK(response)
        let manifest = try V5DistributionManifest.read(index, variant: variant)
        let total = try V5DistributionManifest.size(of: manifest.files)
        let folder = try ModelFiles.safeURL(staging(for: variant).lastPathComponent, under: directory)
        let marker = folder.appendingPathComponent(".manifest-id")
        let manifestID = Data(SHA256.hash(data: index))
        if files.fileExists(atPath: folder.path) {
            let previous = try ModelFiles.safeURL(marker.lastPathComponent, under: folder)
            guard files.fileExists(atPath: previous.path) else { throw IrodoriV5DownloadError.occupied }
            if try Data(contentsOf: previous) != manifestID { try files.removeItem(at: folder) }
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try manifestID.write(to: marker, options: .atomic)
        #if os(iOS)
        var backupExcluded = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try backupExcluded.setResourceValues(values)
        #endif

        // Only consider the caller's explicit MF folder or the managed INT8 installation.
        // The pinned PDD2 index determines the permitted paths, sizes and hashes.
        var reusable: URL?
        if variant == .pdd2 {
            if let localINT8, (try? IrodoriV5ModelBundle.variant(at: localINT8)) == .int8 {
                reusable = localINT8
            } else {
                reusable = installed(.int8)?.directory
            }
        }
        var pending = [V5DistributionManifest.File]()
        var complete: UInt64 = 0
        for entry in manifest.files {
            try Task.checkCancellation()
            let path = try ModelFiles.safeURL(entry.path, under: folder)
            if files.fileExists(atPath: path.path) {
                if try verified(path, entry: entry) {
                    complete += entry.bytes
                    continue
                }
                try Task.checkCancellation()
                try files.removeItem(at: path)
            }
            if let reusable, try linkIfIdentical(entry, from: reusable, to: path) {
                complete += entry.bytes
                continue
            }
            pending.append(entry)
        }
        try Self.storageCapacity(at: folder).check(required: total - complete)
        let localBytes = complete
        progress(.init(receivedBytes: complete, totalBytes: total, file: "", localBytes: localBytes))
        for entry in pending {
            try Task.checkCancellation()
            let path = try ModelFiles.safeURL(entry.path, under: folder)
            try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await download(entry, from: remote, to: path, completed: complete, total: total, localBytes: localBytes, progress: progress)
            complete += entry.bytes
        }
        try Task.checkCancellation()
        for link in manifest.links {
            try Task.checkCancellation()
            let source = try ModelFiles.safeURL(link.source, under: folder)
            let path = try ModelFiles.safeURL(link.path, under: folder)
            if files.fileExists(atPath: path.path) { try files.removeItem(at: path) }
            try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.linkItem(at: source, to: path)
        }
        guard try IrodoriV5ModelBundle.kind(at: folder) == variant else {
            throw IrodoriV5DownloadError.invalidManifest
        }
        try Task.checkCancellation()
        let receipt = Receipt(variant: variant, bundleVersion: manifest.bundleVersion, downloadBytes: total)
        try JSONEncoder().encode(receipt).write(to: folder.appendingPathComponent(".irodori-install.json"), options: .atomic)
        // Moving within the store publishes the complete bundle in one step.
        try files.moveItem(at: folder, to: destination)
        try? files.removeItem(at: destination.appendingPathComponent(".manifest-id"))
        return IrodoriV5InstalledPack(directory: URL(fileURLWithPath: destination.path, isDirectory: true),
                                      variant: variant, bundleVersion: manifest.bundleVersion,
                                      downloadBytes: total)
    }

    /// Call unload() on any engine using this installation before removing it.
    public func remove(_ variant: IrodoriV5ModelKind) throws {
        guard !installing else { throw IrodoriV5DownloadError.busy }
        let lock = try lockStore()
        defer { close(lock) }
        let folder = try ModelFiles.safeURL(variant.localFolder, under: directory)
        guard files.fileExists(atPath: folder.path) else { return }
        guard let receipt = try? Self.receipt(in: folder), receipt.variant == variant else {
            throw IrodoriV5DownloadError.occupied
        }
        try files.removeItem(at: folder)
    }

    public func discardPartial(_ variant: IrodoriV5ModelKind) throws {
        guard !installing else { throw IrodoriV5DownloadError.busy }
        let lock = try lockStore()
        defer { close(lock) }
        let folder = try ModelFiles.safeURL(staging(for: variant).lastPathComponent, under: directory)
        guard files.fileExists(atPath: folder.path) else { return }
        let marker = try ModelFiles.safeURL(".manifest-id", under: folder)
        guard files.fileExists(atPath: marker.path) else { throw IrodoriV5DownloadError.occupied }
        try files.removeItem(at: folder)
    }

    private func lockStore() throws -> Int32 {
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = try ModelFiles.safeURL(".store-lock", under: directory)
        let handle = open(path.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard handle >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(handle)
            if code == EWOULDBLOCK { throw IrodoriV5DownloadError.busy }
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return handle
    }

    private static func receipt(in folder: URL) throws -> Receipt {
        let url = try ModelFiles.safeURL(".irodori-install.json", under: folder)
        return try JSONDecoder().decode(Receipt.self, from: Data(contentsOf: url))
    }

    private static func requireOK(_ response: URLResponse) throws {
        guard let code = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
        if [401, 403, 404].contains(code) { throw IrodoriV5DownloadError.unavailable }
        guard code == 200 else { throw IrodoriV5DownloadError.httpStatus(code) }
    }

    private func verified(_ file: URL, entry: V5DistributionManifest.File) throws -> Bool {
        let attributes = try files.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.size] as? NSNumber)?.uint64Value == entry.bytes else { return false }
        return try ModelFiles.checksum(file, checkingCancellation: true) == entry.sha256
    }

    /// Never write through a shared file. Invalid partials are unlinked before retry.
    /// If sharing is unavailable (for example across volumes), download this file instead.
    private func linkIfIdentical(_ entry: V5DistributionManifest.File, from root: URL, to path: URL) throws -> Bool {
        guard let source = try? ModelFiles.safeURL(entry.path, under: root),
              files.fileExists(atPath: source.path) else { return false }
        do {
            guard try verified(source, entry: entry) else { return false }
            try Task.checkCancellation()
            try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try files.linkItem(at: source, to: path)
            return true
        } catch {
            try Task.checkCancellation()
            return false
        }
    }

    private func download(_ entry: V5DistributionManifest.File, from base: URL, to path: URL,
                          completed: UInt64, total: UInt64, localBytes: UInt64,
                          progress: @escaping @Sendable (IrodoriV5DownloadProgress) -> Void) async throws {
        let delegate = FileDownloadProgress { received in
            progress(.init(receivedBytes: completed + min(received, entry.bytes), totalBytes: total, file: entry.path, localBytes: localBytes))
        }
        progress(.init(receivedBytes: completed, totalBytes: total, file: entry.path, localBytes: localBytes))
        let (temporary, response) = try await session.download(from: base.appendingPathComponent(entry.path), delegate: delegate)
        defer { try? files.removeItem(at: temporary) }
        try Self.requireOK(response)
        try Task.checkCancellation()
        guard try verified(temporary, entry: entry) else { throw IrodoriV5DownloadError.corruptFile(entry.path) }
        try files.moveItem(at: temporary, to: path)
        progress(.init(receivedBytes: completed + entry.bytes, totalBytes: total, file: entry.path, localBytes: localBytes))
    }
}

private final class FileDownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let update: @Sendable (UInt64) -> Void

    init(update: @escaping @Sendable (UInt64) -> Void) { self.update = update }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        update(UInt64(max(0, totalBytesWritten)))
    }
}

public extension IrodoriV5ModelSource {
    static let fastDecoder = try! Self(
        huggingFaceRepository: "AILogDev/Semantic-DACVAE-Japanese-32dim-Fast-Decoder-CoreML",
        revision: "v0.1.0")
}

/// The optional 24 kHz decoder works with Small MF and PDD2.
/// The standard decoder is part of the base installation.
public enum IrodoriV5Decoder: String, CaseIterable, Sendable, Codable {
    case standard, fastANE

    private static let index: [String: [V5DistributionManifest.File]] = {
        guard let url = Bundle.module.url(forResource: "DecoderFiles", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let files = try? JSONDecoder().decode([String: [V5DistributionManifest.File]].self, from: data)
        else { return [:] }
        return files
    }()

    fileprivate var variant: String { "ane" }
    fileprivate var entries: [V5DistributionManifest.File] { self == .fastANE ? Self.index[variant] ?? [] : [] }
    public var downloadBytes: UInt64 { entries.reduce(0) { $0 + $1.bytes } }

    fileprivate func folder(_ root: URL, partial: Bool = false) throws -> URL {
        guard self != .standard, !entries.isEmpty else { throw IrodoriV5DownloadError.invalidManifest }
        let name = "Fast-" + variant.uppercased()
        return try ModelFiles.safeURL(partial ? ".\(name)-download" : name, under: root)
    }

    fileprivate func marker(in folder: URL) throws -> URL {
        try ModelFiles.safeURL(".irodori-decoder", under: folder)
    }

    fileprivate var receipt: Data {
        Data(([rawValue] + entries.map { $0.path + ":" + $0.sha256 }).joined(separator: "\n").utf8)
    }

    fileprivate func owns(_ folder: URL) -> Bool {
        (try? Data(contentsOf: marker(in: folder))) == receipt
    }

    fileprivate func size(_ entry: V5DistributionManifest.File, in folder: URL) -> UInt64 {
        guard let url = try? ModelFiles.safeURL(entry.path, under: folder),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              (attrs[.size] as? NSNumber)?.uint64Value == entry.bytes else { return 0 }
        return entry.bytes
    }

    /// Hash once when opening a decoder, never on a text edit or warm synthesis.
    func verifiedGraph(in root: URL) throws -> URL {
        let folder = try folder(root)
        guard owns(folder) else { throw IrodoriV5Error.model("モデル画面から Fast Decoder を追加してください。") }
        for entry in entries {
            let url = try ModelFiles.safeURL(entry.path, under: folder)
            guard size(entry, in: folder) == entry.bytes,
                  try ModelFiles.checksum(url, checkingCancellation: true) == entry.sha256
            else { throw IrodoriV5DownloadError.corruptFile(entry.path) }
        }
        return try ModelFiles.safeURL("ANE128.mlmodelc", under: folder)
    }
}

extension IrodoriV5ModelStore {
    public nonisolated func installedDecoder(_ kind: IrodoriV5Decoder) -> URL? {
        guard let folder = try? kind.folder(directory), kind.owns(folder),
              kind.entries.allSatisfy({ kind.size($0, in: folder) == $0.bytes }) else { return nil }
        return folder
    }

    public nonisolated func partialDecoderBytes(_ kind: IrodoriV5Decoder) -> UInt64? {
        guard let folder = try? kind.folder(directory, partial: true), kind.owns(folder) else { return nil }
        return kind.entries.reduce(0) { $0 + kind.size($1, in: folder) }
    }

    /// Install from a pinned release or mirror. Completed files survive cancellation.
    @discardableResult
    public func installDecoder(_ kind: IrodoriV5Decoder, from source: IrodoriV5ModelSource = .fastDecoder,
        progress: @escaping @Sendable (IrodoriV5DownloadProgress) -> Void = { _ in }) async throws -> URL {
        try await stageDecoder(kind, root: source.resolveRoot, progress: progress)
    }

    /// Import a local copy of the distribution with the same checks as an online install.
    @discardableResult
    public func installDecoder(_ kind: IrodoriV5Decoder, fromDirectory root: URL,
        progress: @escaping @Sendable (IrodoriV5DownloadProgress) -> Void = { _ in }) async throws -> URL {
        guard root.isFileURL else { throw IrodoriV5DownloadError.invalidSource }
        return try await stageDecoder(kind, root: root, progress: progress)
    }

    private func stageDecoder(_ kind: IrodoriV5Decoder, root: URL,
        progress: @escaping @Sendable (IrodoriV5DownloadProgress) -> Void) async throws -> URL {
        guard !installing else { throw IrodoriV5DownloadError.busy }
        let lock = try lockStore()
        installing = true
        defer { close(lock); installing = false }
        let target = try kind.folder(directory)
        let partial = try kind.folder(directory, partial: true)
        if files.fileExists(atPath: target.path) {
            guard kind.owns(target) else { throw IrodoriV5DownloadError.occupied }
            do {
                _ = try kind.verifiedGraph(in: directory)
                return target
            } catch IrodoriV5DownloadError.corruptFile {
                try files.moveItem(at: target, to: partial)
            }
        }
        if files.fileExists(atPath: partial.path) {
            guard kind.owns(partial) else { throw IrodoriV5DownloadError.occupied }
        } else {
            try files.createDirectory(at: partial, withIntermediateDirectories: false)
            try kind.receipt.write(to: kind.marker(in: partial), options: .atomic)
        }
        var managed = partial
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? managed.setResourceValues(values)
        var pending = [V5DistributionManifest.File]()
        var complete: UInt64 = 0
        let total = kind.downloadBytes
        for entry in kind.entries {
            try Task.checkCancellation()
            let file = try ModelFiles.safeURL(entry.path, under: partial)
            if files.fileExists(atPath: file.path) {
                if try verified(file, entry: entry) { complete += entry.bytes; continue }
                guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
                else { throw IrodoriV5DownloadError.occupied }
                try files.removeItem(at: file)
            }
            pending.append(entry)
        }
        try Self.storageCapacity(at: partial).check(required: total - complete)
        let base = root.isFileURL ? try ModelFiles.safeURL(kind.variant, under: root)
                                  : root.appendingPathComponent(kind.variant)
        for entry in pending {
            try Task.checkCancellation()
            let path = try ModelFiles.safeURL(entry.path, under: partial)
            try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            if base.isFileURL {
                let original = try ModelFiles.safeURL(entry.path, under: base)
                guard try verified(original, entry: entry) else { throw IrodoriV5DownloadError.corruptFile(entry.path) }
                try files.copyItem(at: original, to: path)
                guard try verified(path, entry: entry) else { throw IrodoriV5DownloadError.corruptFile(entry.path) }
            } else {
                try await download(entry, from: base, to: path, completed: complete, total: total,
                                   localBytes: 0, progress: progress)
            }
            complete += entry.bytes
            progress(.init(receivedBytes: complete, totalBytes: total, file: entry.path, localBytes: 0))
        }
        try Task.checkCancellation()
        try files.moveItem(at: partial, to: target)
        return target
    }

    /// Unload engines using this decoder first. Base models are left intact.
    public func removeDecoder(_ kind: IrodoriV5Decoder) throws {
        guard !installing else { throw IrodoriV5DownloadError.busy }
        let lock = try lockStore()
        defer { close(lock) }
        let folders = try [kind.folder(directory), kind.folder(directory, partial: true)]
            .filter { files.fileExists(atPath: $0.path) }
        guard folders.allSatisfy({ kind.owns($0) }) else { throw IrodoriV5DownloadError.occupied }
        for folder in folders { try files.removeItem(at: folder) }
    }
}
