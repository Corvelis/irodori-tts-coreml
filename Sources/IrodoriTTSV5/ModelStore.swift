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
