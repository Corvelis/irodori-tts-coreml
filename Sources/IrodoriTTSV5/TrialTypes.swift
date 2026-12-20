import Darwin
import Foundation

public enum IrodoriV5Error: LocalizedError {
    case missingModels
    case input(String)
    case model(String)
    case durationLimit(Int)

    public var errorDescription: String? {
        switch self {
        case .missingModels: return "PDD2 または Small MF のモデル一式を用意してください。"
        case let .input(message), let .model(message): return message
        case let .durationLimit(frames): return "1回の合成は約\(Double(frames) / 25)秒までです。文章を短くしてください。"
        }
    }
}

public struct IrodoriV5Request: Sendable, Equatable {
    public let text: String
    public let style: String
    public let seed: UInt32
    public let referenceURL: URL?
    /// Fast decoders require a separate installation. Input references stay at 48 kHz.
    public var decoder: IrodoriV5Decoder = .standard

    /// Inline v5 tags (for example, <whisper>…</whisper>) belong in text.
    public init(text: String, style: String = "", seed: UInt32 = 11, referenceURL: URL? = nil) {
        self.text = text
        self.style = style
        self.seed = seed
        self.referenceURL = referenceURL
    }
}

public struct IrodoriV5Result: Sendable {
    public let samples: [Float]
    public let seed: UInt32
    public let metrics: IrodoriV5Metrics

    public let sampleRate: Int

    public func writeWAV(to url: URL) throws {
        // The Fast Decoder has no limiter. Preserve the raw FP32 result and apply
        // one gain to the whole utterance only when PCM16 would saturate.
        if sampleRate == 24_000 {
            let peak = samples.reduce(Float.zero) { max($0, abs($1)) }
            if peak > 1 {
                let gain = 0.999 / peak
                try IrodoriV5Audio.writeWAV(samples.map { $0 * gain }, at: url, sampleRate: sampleRate)
                return
            }
        }
        try IrodoriV5Audio.writeWAV(samples, at: url, sampleRate: sampleRate)
    }
}

public struct IrodoriV5Metrics: Codable, Sendable {
    public let audioSeconds: Double
    public let synthesisMS: Double
    public let loadMS: Double
    public let referenceMS: Double
    public let textMS: Double
    public let styleMS: Double
    public let durationMS: Double
    public let ditMS: Double
    public let decoderMS: Double
    public let memory: IrodoriV5Memory
    public let segments: Int
    public let longestTextTokens: Int
    public let latentFrames: Int
    public let ditComputeUnits: String?
    public var flexibleDecoderUsed: Bool? = nil

    public var rtf: Double { synthesisMS / 1_000 / audioSeconds }
    public var elapsedMS: Double { synthesisMS + loadMS }
    public var totalRTF: Double { elapsedMS / 1_000 / audioSeconds }
}

public struct IrodoriV5Memory: Codable, Sendable {
    public let startBytes: UInt64?
    public let peakBytes: UInt64?
    public let endBytes: UInt64?

    public static func current() -> UInt64? {
        var info = task_vm_info_data_t()
        let limit = MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(limit)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: limit) { buffer in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), buffer, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : nil
    }
}

final class MemorySampler: @unchecked Sendable {
    private let lock = NSLock()
    private let timer: DispatchSourceTimer
    private let start: UInt64?
    private var peak: UInt64?

    init() {
        start = IrodoriV5Memory.current()
        peak = start
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "Irodori RAM", qos: .utility))
        timer.schedule(deadline: .now() + .milliseconds(20), repeating: .milliseconds(20), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in _ = self?.sample() }
        timer.resume()
    }

    deinit { timer.cancel() }

    private func sample() -> UInt64? {
        let current = IrodoriV5Memory.current()
        if let current {
            lock.lock()
            peak = max(peak ?? 0, current)
            lock.unlock()
        }
        return current
    }

    func finish() -> IrodoriV5Memory {
        timer.cancel()
        let end = sample()
        lock.lock()
        let sampledPeak = peak
        lock.unlock()
        return IrodoriV5Memory(startBytes: start, peakBytes: sampledPeak, endBytes: end)
    }
}

func monotonicMS() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000 }

/// Small MF precisions. Keep this two-case type stable for existing Swift clients.
public enum IrodoriV5ModelVariant: String, CaseIterable, Codable, Sendable {
    case int8, fp16

    public var label: String { rawValue.uppercased() }
    public var localFolder: String { self == .int8 ? "Models-INT8" : "Models" }
}

/// Model packs have separate storage identities even when their weight precision is the same.
/// Raw values also identify existing receipts, preferences and partial downloads.
public enum IrodoriV5ModelKind: String, CaseIterable, Codable, Sendable {
    case pdd2
    case mfInt8 = "int8"
    case mfFP16 = "fp16"

    public init(_ variant: IrodoriV5ModelVariant) {
        switch variant {
        case .int8: self = .mfInt8
        case .fp16: self = .mfFP16
        }
    }

    public var label: String { rawValue.uppercased() }
    public var localFolder: String {
        switch self {
        case .pdd2: return "Models-PDD2"
        case .mfInt8: return IrodoriV5ModelVariant.int8.localFolder
        case .mfFP16: return IrodoriV5ModelVariant.fp16.localFolder
        }
    }
}

public enum IrodoriV5ModelBundle {
    public static func kind(at directory: URL) throws -> IrodoriV5ModelKind {
        if IrodoriV5Distillation.standalonePDD2(at: directory) != nil { return .pdd2 }
        return try IrodoriV5ModelKind(variant(at: directory))
    }

    /// Detect a Small MF model. Do not treat a standalone PDD2 pack as Small MF INT8.
    public static func variant(at directory: URL) throws -> IrodoriV5ModelVariant {
        let manifest = try TrialModelManifest.load(from: directory)
        guard manifest.pddSteps == nil else { throw IrodoriV5Error.missingModels }
        return manifest.weightFormat ?? .fp16
    }

    public static func installedBytes(at root: URL) -> UInt64 {
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return 0 }
        var seen = Set<UInt64>()
        var bytes: UInt64 = 0
        for case let url as URL in entries {
            var info = stat()
            if lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, seen.insert(info.st_ino).inserted {
                bytes += UInt64(info.st_blocks) * 512
            }
        }
        return bytes
    }
}

struct TrialModelManifest: Decodable, Sendable {
    typealias WeightFormat = IrodoriV5ModelVariant

    struct Function: Decodable, Equatable, Sendable {
        let frames: Int
        let context: Int
        let name: String
    }

    let version: Int
    let sampleRate: Int
    let stage1Widths: [Int]
    let ditFunctions: [Function]
    let textTokenCapacity: Int?
    let weightFormat: WeightFormat?
    let sharedDiTSHA256: String?
    let pddSteps: Int?

    var isINT8: Bool { weightFormat == .int8 }

    static let requiredFiles = [
        "manifest.json", "tokenizer.json", "text-embeddings.f2", "style-embeddings.f2", "step-tables.f2",
        "text-condition.mlmodelc", "style-condition.mlmodelc", "speaker-condition.mlmodelc", "duration-weights.f32",
        "dit.mlmodelc/weights/weight.bin", "dit-f128k256.mlmodelc/coremldata.bin", "dit-f256k256.mlmodelc/coremldata.bin",
        "dacvae_encode_stats.mlmodelc", "decoder_stage_0.mlmodelc", "decoder-stage1.mlmodelc",
        "decoder_stage_2_2d_fixed_w128.mlmodelc", "decoder_stage_2_2d_fixed_w256.mlmodelc", "decoder_stage_2_2d_fixed_w336.mlmodelc",
        "decoder_stage_2_2d_fixed_w768.mlmodelc", "decoder_stage_3_2d_fixed_w1536.mlmodelc",
        "decoder_stage_3_2d_fixed_w3360.mlmodelc",
    ]

    static let standaloneFiles = [
        "manifest.json", "tokenizer.json", "text-embeddings.f2", "style-embeddings.f2", "step-tables.f2",
        "text-speed.mlmodelc", "duration-speed.mlmodelc", "duration-weights.f32",
        "style-condition.mlmodelc", "speaker-condition.mlmodelc", "dacvae_encode_stats.mlmodelc",
        "dit.mlmodelc/weights/weight.bin", "dit-f128k256.mlmodelc/coremldata.bin",
        "dit-f256k256.mlmodelc/coremldata.bin", "wave384.mlmodelc", "exact384.mlmodelc/coremldata.bin",
        "exact384.mlmodelc/model.mil", "PhasePads/pad384f48.mlmodelc/weights/weight.bin"
    ] + [32, 48, 56, 64, 80, 120].flatMap { size in
        ["coremldata.bin", "model.mil"].map { "PhasePads/pad384f\(size).mlmodelc/\($0)" }
    }

    static func load(from root: URL, definition: URL? = nil,
                     standalonePDD2: Bool = false) throws -> TrialModelManifest {
        let files = standalonePDD2 ? standaloneFiles : requiredFiles
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }) else {
            throw IrodoriV5Error.missingModels
        }
        let url = definition ?? root.appendingPathComponent("manifest.json")
        let manifest = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard manifest.version == 2, manifest.sampleRate == 48_000,
              !manifest.stage1Widths.isEmpty, !manifest.ditFunctions.isEmpty,
              manifest.ditFunctions.allSatisfy({ ["dit", "dit-f128k256", "dit-f256k256"].contains($0.name) }),
              [32, 64].contains(manifest.textTokenCapacity ?? 32) else {
            throw IrodoriV5Error.model("モデルの形式を確認してください。")
        }
        if manifest.isINT8 {
            guard manifest.textTokenCapacity == 64, manifest.sharedDiTSHA256?.count == 64,
                  manifest.ditFunctions == [
                      Function(frames: 128, context: 96, name: "dit"),
                      Function(frames: 128, context: 256, name: "dit-f128k256"),
                      Function(frames: 256, context: 256, name: "dit-f256k256"),
                  ], [13, 24, 28].allSatisfy(manifest.stage1Widths.contains) else {
                throw IrodoriV5Error.model("INT8モデルの構成を確認してください。")
            }
            let containers = files.filter { $0.hasSuffix(".mlmodelc") } + ["dit.mlmodelc"]
            for name in containers {
                let directory = root.appendingPathComponent(name)
                for file in ["coremldata.bin", "model.mil", "weights/weight.bin"] {
                    guard FileManager.default.fileExists(atPath: directory.appendingPathComponent(file).path)
                    else { throw IrodoriV5Error.missingModels }
                }
            }
            for shape in manifest.ditFunctions {
                guard FileManager.default.fileExists(atPath: root.appendingPathComponent("\(shape.name).mlmodelc/model.mil").path)
                else { throw IrodoriV5Error.missingModels }
            }
        }
        return manifest
    }
}
