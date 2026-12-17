import CryptoKit
import Foundation
import IrodoriModelFiles

public struct IrodoriV5ModelSource: Sendable {
    let resolveRoot: URL

    public static let preview = try! Self(
        huggingFaceRepository: "AILogDev/Irodori-TTS-v5-Small-MF-CoreML", revision: "v0.1.0")

    public static let pdd2 = try! Self(
        huggingFaceRepository: "AILogDev/Irodori-TTS-v5-Small-PDD-CoreML", revision: "v0.1.0")

    /// Use a release tag or a commit SHA to keep the model and its manifest together.
    public init(huggingFaceRepository: String, revision: String) throws {
        let parts = huggingFaceRepository.split(separator: "/", omittingEmptySubsequences: false)
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        guard parts.count == 2, (parts.map(String.init) + [revision]).allSatisfy({
            !$0.isEmpty && $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy(allowed.contains)
        }) else { throw IrodoriV5DownloadError.invalidSource }
        resolveRoot = URL(string: "https://huggingface.co")!
            .appendingPathComponent(huggingFaceRepository)
            .appendingPathComponent("resolve")
            .appendingPathComponent(revision)
    }

    /// Root of an HTTPS mirror, or a local HTTP server on loopback for development.
    public init(resolveRoot: URL) throws {
        let local = ["127.0.0.1", "localhost", "::1", "[::1]"].contains(resolveRoot.host ?? "")
        guard resolveRoot.host != nil, resolveRoot.user == nil, resolveRoot.password == nil,
              resolveRoot.query == nil, resolveRoot.fragment == nil,
              resolveRoot.scheme == "https" || (local && resolveRoot.scheme == "http") else {
            throw IrodoriV5DownloadError.invalidSource
        }
        self.resolveRoot = resolveRoot
    }
}

public struct IrodoriV5DownloadProgress: Sendable {
    public let receivedBytes: UInt64
    public let totalBytes: UInt64
    public let file: String
    /// Bytes satisfied by verified local files before this transfer.
    public let localBytes: UInt64
    public var transferBytes: UInt64 { totalBytes - localBytes }

    public var fraction: Double { totalBytes == 0 ? 0 : Double(receivedBytes) / Double(totalBytes) }
}

public enum IrodoriV5DownloadError: LocalizedError, Sendable {
    case invalidSource
    case unavailable
    case httpStatus(Int)
    case busy
    case occupied
    case invalidManifest
    case corruptFile(String)
    case insufficientSpace(required: UInt64, available: UInt64)

    public var errorDescription: String? {
        switch self {
        case .invalidSource: return "モデル配布先のURLを確認してください。"
        case .unavailable: return "指定したモデルの公開版を取得できませんでした。配布先とリビジョンを確認してください。"
        case .httpStatus(let code): return "モデルのダウンロードに失敗しました（HTTP \(code)）。"
        case .busy: return "モデルを処理中です。完了後にもう一度お試しください。"
        case .occupied: return "モデルの保存先にほかのファイルがあります。"
        case .invalidManifest: return "配布マニフェストとモデルの構成が一致しません。"
        case .corruptFile(let path): return "ダウンロードしたファイルを検証できませんでした。\n\(path)"
        case .insufficientSpace(let required, let available):
            let needed = ByteCountFormatter.string(fromByteCount: Int64(clamping: required), countStyle: .file)
            let free = ByteCountFormatter.string(fromByteCount: Int64(clamping: available), countStyle: .file)
            return "空き容量が足りません。追加で必要な容量 \(needed)／空き \(free)"
        }
    }
}

struct V5DistributionManifest: Decodable {
    struct File: Decodable {
        let path: String
        let bytes: UInt64
        let sha256: String
    }
    struct Link: Decodable {
        let path: String
        let source: String
    }
    let format: String
    let bundleVersion: String
    let variant: IrodoriV5ModelVariant
    let files: [File]
    let links: [Link]

    static let standaloneIndexSHA256 = "a7993e8a991585000e3e5656ee313dd0bca2cd50538c3b16a8f17237c09e5b6a"
    static let standaloneBytes: UInt64 = 1458689467

    static func read(_ data: Data, variant: IrodoriV5ModelVariant) throws -> Self {
        let standalone = variant == .pdd2
        if standalone {
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard hash == standaloneIndexSHA256 else { throw IrodoriV5DownloadError.invalidManifest }
        }
        guard let value = try? JSONDecoder().decode(Self.self, from: data),
              value.format == (standalone ? "irodori-v5-pdd-standalone-v1" : "irodori-v5-coreml-distribution-v1"),
              !standalone || value.bundleVersion == "v0.1.0",
              value.variant == variant, !value.bundleVersion.isEmpty else {
            throw IrodoriV5DownloadError.invalidManifest
        }
        let files = Set(value.files.map(\.path))
        let allPaths = value.files.map(\.path) + value.links.map(\.path)
        guard files.contains("manifest.json"),
              Set(allPaths.map { $0.precomposedStringWithCanonicalMapping.lowercased() }).count == allPaths.count,
              value.links.allSatisfy({ files.contains($0.source) }),
              value.files.allSatisfy({ $0.bytes > 0 && $0.sha256.count == 64 &&
                  $0.sha256.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } })
              else { throw IrodoriV5DownloadError.invalidManifest }

        let pathSet = Set(allPaths.map { $0.precomposedStringWithCanonicalMapping.lowercased() })
        for path in allPaths {
            let parts = try ModelFiles.components(of: path)
            guard !parts.contains(where: { $0.hasPrefix(".") }),
                  !(1..<parts.count).contains(where: {
                      pathSet.contains(parts.prefix($0).joined(separator: "/").precomposedStringWithCanonicalMapping.lowercased())
                  }) else { throw IrodoriV5DownloadError.invalidManifest }
        }
        let supplied = Set(allPaths)
        for role in (standalone ? TrialModelManifest.standaloneFiles : TrialModelManifest.requiredFiles) {
            if role.hasSuffix(".mlmodelc") {
                guard supplied.contains(role + "/coremldata.bin"),
                      supplied.contains(role + "/model.mil"),
                      supplied.contains(role + "/weights/weight.bin") else { throw IrodoriV5DownloadError.invalidManifest }
            } else {
                guard supplied.contains(role) else { throw IrodoriV5DownloadError.invalidManifest }
            }
        }
        let bytes = try Self.size(of: value.files)
        guard !standalone || bytes == standaloneBytes else { throw IrodoriV5DownloadError.invalidManifest }
        return value
    }

    static func size(of files: [File]) throws -> UInt64 {
        var size: UInt64 = 0
        for entry in files {
            let (total, overflow) = size.addingReportingOverflow(entry.bytes)
            guard !overflow else { throw IrodoriV5DownloadError.invalidManifest }
            size = total
        }
        return size
    }
}
