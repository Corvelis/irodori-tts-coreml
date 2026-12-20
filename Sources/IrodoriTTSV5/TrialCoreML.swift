#if arch(arm64)
import CoreML
import CryptoKit
import Darwin
import Foundation

final class TrialModels {
    private struct Entry {
        let name: String
        let function: String?
        let model: MLModel
    }

    let root: URL
    let ditDirectory: URL
    let distillation: IrodoriV5Distillation?
    let manifest: TrialModelManifest
    private let componentOverrides: URL?
    // The INT8 graphs share the original weight file.
    private var compactPlans = [TrialModelManifest.Function]()
    private var useBasePlan = false
    private var allowShortPlan: Bool {
        distillation?.standalone == true && distillation?.accelerated == true &&
            ProcessInfo.processInfo.physicalMemory >= 7 * 1024 * 1024 * 1024
    }
    private(set) var flexibleURL: URL?
    private var padded = [String: URL]()
    var warmedPads = Set<Int>()
    private(set) var padWidths = [Int]()
    var hasPads: Bool { padWidths.contains(80) }
    private(set) var usedFlexibleDecoder = false

    func disableFlexibleDecoder() {
        flexibleURL = nil
        padded.removeAll()
        padWidths.removeAll()
        cached["pad"] = nil
        cached["flexible"] = nil
    }

    func didDecodeFlexibly() { usedFlexibleDecoder = true }
    private var cached = [String: [Entry]]()
    private(set) var loadMS = 0.0
    private var usedANE = false
    private var usedGPU = false
    var ditComputeUnits: String? {
        if usedANE && usedGPU { return "CPU + ANE / CPU + GPU" }
        if usedANE { return "CPU + ANE" }
        return usedGPU ? "CPU + GPU" : nil
    }

    init(root: URL, componentOverrides: URL? = nil, useCompactPlans: Bool = false,
         distillation: IrodoriV5Distillation? = nil) throws {
        self.root = root
        self.distillation = distillation
        self.ditDirectory = distillation?.generatorDirectory ?? root
        self.componentOverrides = componentOverrides
        let standalone = distillation?.standalone == true
        if let distillation {
            guard distillation.isInstalled, standalone ? distillation.directory == root :
                    try TrialModelManifest.load(from: root).isINT8 else {
                throw IrodoriV5Error.model("INT8 と選択した DeNA モデルの配置を確認してください。")
            }
        }
        let files = FileManager.default
        let definition = ((distillation?.generatorDirectory ?? componentOverrides)?.appendingPathComponent("manifest.json"))
            .flatMap { files.fileExists(atPath: $0.path) ? $0 : nil }
        manifest = try TrialModelManifest.load(from: root, definition: definition, standalonePDD2: standalone)
        if let steps = manifest.pddSteps {
            guard let mode = distillation?.generator, mode != .mf, mode.steps == steps else {
                throw IrodoriV5Error.model("PDD のステップ数が一致しません。")
            }
        } else if distillation?.generatorDirectory != nil {
            throw IrodoriV5Error.model("PDD の構成が見つかりません。")
        }
        let original = ditDirectory.appendingPathComponent("dit.mlmodelc/weights/weight.bin")
        var checkedOriginal = false
        for shape in manifest.ditFunctions where shape.name != "dit" {
            let directory = ditDirectory.appendingPathComponent("\(shape.name).mlmodelc/weights")
            let destination = directory.appendingPathComponent("weight.bin")
            let exists = files.fileExists(atPath: destination.path)
            if manifest.isINT8, let digest = manifest.sharedDiTSHA256 {
                // An ordinary file copy (e.g. from Files) can expand the hard links.
                // Validate distinct files before coalescing them. A previously linked
                // installation only needs stat calls on subsequent session starts.
                var source = stat(), target = stat()
                if exists, lstat(original.path, &source) == 0, lstat(destination.path, &target) == 0,
                   source.st_dev == target.st_dev, source.st_ino == target.st_ino { continue }
                if !checkedOriginal {
                    try Self.verifyWeights(original, digest: digest)
                    checkedOriginal = true
                }
                if exists {
                    try Self.verifyWeights(destination, digest: digest)
                    try Self.replaceWithLink(destination, to: original)
                    continue
                }
            }
            if !exists {
                try files.createDirectory(at: directory, withIntermediateDirectories: true)
                do { try files.linkItem(at: original, to: destination) }
                catch { if !files.fileExists(atPath: destination.path) { throw error } }
            }
        }
        if let ext = distillation, ext.accelerated,
           let graph = ext.flexibleDecoder, let source = ext.decoderDirectory {
            let weights = graph.appendingPathComponent("weights")
            let target = weights.appendingPathComponent("weight.bin")
            let shared = source.appendingPathComponent("weights/weight.bin")
            if !files.fileExists(atPath: target.path) {
                try? files.createDirectory(at: weights, withIntermediateDirectories: true)
                try? files.linkItem(at: shared, to: target)
            }
            var a = stat(), b = stat()
            if lstat(shared.path, &a) == 0, lstat(target.path, &b) == 0,
               a.st_dev == b.st_dev, a.st_ino == b.st_ino {
                flexibleURL = graph
                // Polyphase Conv2D changes the transpose-convolution weight layout.
                // Keep this pack separate from the original wave/exact/Pads links.
                let phase = ext.directory.appendingPathComponent("PhasePads")
                let packed = phase.appendingPathComponent("pad384f48.mlmodelc/weights/weight.bin")
                if files.fileExists(atPath: packed.path),
                   (try? Self.verifyWeights(packed, digest: Self.phaseDigest)) != nil {
                    padded = Self.resolvePads(in: phase, sharing: packed)
                }
                // Each width keeps its own GPU working buffers even with shared weights.
                // Keep both selected plans warm, including when crossing a segment boundary.
                if ext.compactMemory, padded["pad384f48"] != nil, padded["pad384f80"] != nil {
                    padWidths = [48, 80]
                } else {
                    if padded.count != Self.padSizes.count {
                        padded = Self.resolvePads(in: ext.directory.appendingPathComponent("Pads"), sharing: shared)
                    }
                    padWidths = Self.padSizes.filter { padded["pad384f" + String($0)] != nil }
                }
            }
        }
        if useCompactPlans || distillation?.accelerated == true, manifest.isINT8, distillation?.compactMemory != true || allowShortPlan {
            for (frames, context) in [(64, 96), (128, 32)] {
                if distillation?.accelerated == true && frames != 64 { continue }
                let name = "dit-f\(frames)k\(context)"
                let directory = ditDirectory.appendingPathComponent(name + ".mlmodelc")
                guard ["coremldata.bin", "model.mil"].allSatisfy({
                    files.fileExists(atPath: directory.appendingPathComponent($0).path)
                }) else { continue }
                let target = directory.appendingPathComponent("weights/weight.bin")
                if !files.fileExists(atPath: target.path) {
                    try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? files.linkItem(at: original, to: target)
                }
                var source = stat(), copy = stat()
                guard lstat(original.path, &source) == 0, lstat(target.path, &copy) == 0,
                      source.st_dev == copy.st_dev, source.st_ino == copy.st_ino else { continue }
                compactPlans.append(.init(frames: frames, context: context, name: name))
            }
        }
        Self.shareIdenticalDecoderWeights(in: root)
    }

    private static let padSizes = [32, 48, 56, 64, 80, 120]
    private static let phaseDigest = "67c3b01f64a5bc6890f2f23aaaac49126bd2bafd0fe1f0ba7b8b6efa7e0ad8b4"

    static func resolvePads(in directory: URL, sharing shared: URL) -> [String: URL] {
        let files = FileManager.default
        var source = stat()
        guard lstat(shared.path, &source) == 0, source.st_mode & S_IFMT == S_IFREG else { return [:] }
        var result = [String: URL]()
        for width in padSizes {
            let name = "pad384f" + String(width)
            let folder = directory.appendingPathComponent(name + ".mlmodelc")
            guard ["model.mil", "coremldata.bin"].allSatisfy({
                files.fileExists(atPath: folder.appendingPathComponent($0).path)
            }) else { continue }
            let blob = folder.appendingPathComponent("weights/weight.bin")
            if !files.fileExists(atPath: blob.path) {
                try? files.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? files.linkItem(at: shared, to: blob)
            }
            var linked = stat()
            if lstat(blob.path, &linked) == 0, linked.st_dev == source.st_dev, linked.st_ino == source.st_ino {
                result[name] = folder
            }
        }
        return result
    }

    private static func verifyWeights(_ url: URL, digest: String) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            let more = try autoreleasepool {
                guard let data = try file.read(upToCount: 1_048_576), !data.isEmpty else { return false }
                hash.update(data: data)
                return true
            }
            if !more { break }
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == digest else {
            throw IrodoriV5Error.model("INT8の重みが一致しません。Models-INT8 フォルダを確認してください。")
        }
    }

    private static func replaceWithLink(_ copy: URL, to original: URL) throws {
        let files = FileManager.default
        let link = copy.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).weights")
        defer { try? files.removeItem(at: link) }
        try files.linkItem(at: original, to: link)
        guard rename(link.path, copy.path) == 0 else {
            throw IrodoriV5Error.model("モデルの重みを共有できませんでした。")
        }
    }

    var cachedShortDecoder: MLModel? {
        cached["decoder1"]?.first { $0.name == "decoder-stage1" && $0.function == "f28" }?.model
    }

    private var fastWave: FastDecoder?

    func fastDecoder(root: URL) throws -> FastDecoder {
        if let fastWave { return fastWave }
        let start = monotonicMS()
        defer { loadMS += monotonicMS() - start }
        let url = try IrodoriV5Decoder.fastANE.verifiedGraph(in: root)
        let decoder = try FastDecoder(url: url)
        fastWave = decoder
        return decoder
    }

    func resetLoadTimer() {
        loadMS = 0
        usedANE = false
        usedGPU = false
        usedFlexibleDecoder = false
    }

    static func shareIdenticalDecoderWeights(in root: URL) {
        let groups = [
            ["decoder_stage_2_2d_fixed_w128", "decoder_stage_2_2d_fixed_w256",
             "decoder_stage_2_2d_fixed_w336", "decoder_stage_2_2d_fixed_w768"],
            ["decoder_stage_3_2d_fixed_w1536", "decoder_stage_3_2d_fixed_w3360"],
        ]
        for group in groups {
            let weights = group.map { root.appendingPathComponent("\($0).mlmodelc/weights/weight.bin") }
            guard let original = weights.first else { continue }
            var source = stat()
            guard lstat(original.path, &source) == 0, source.st_mode & S_IFMT == S_IFREG else { continue }
            for copy in weights.dropFirst() {
                var target = stat()
                guard lstat(copy.path, &target) == 0, target.st_mode & S_IFMT == S_IFREG,
                      source.st_ino != target.st_ino, source.st_size == target.st_size,
                      let originalData = try? Data(contentsOf: original, options: .alwaysMapped),
                      let copyData = try? Data(contentsOf: copy, options: .alwaysMapped),
                      originalData == copyData else { continue }
                try? replaceWithLink(copy, to: original)
            }
        }
    }

    @available(iOS 18.0, *)
    func selectDiT(frames: Int, context: Int, preparing: Bool) throws -> (TrialModelManifest.Function, MLModel) {
        guard let base = manifest.ditFunctions.first(where: { $0.frames >= frames && $0.context >= context }) else {
            throw IrodoriV5Error.input("文章を短くするか、参照音声を30秒以内にしてください。")
        }
        // Use one plan for both plain text and reference-conditioned normal sentences.
        // Keep the short plan independent of the long-input cache.
        if distillation?.accelerated == true {
            if let plan = compactPlans.first(where: { $0.frames == 64 && $0.frames >= frames && $0.context >= context }) {
                do { return (plan, try ditModel(plan)) }
                catch {
                    try Task.checkCancellation()
                    compactPlans.removeAll { $0.name == plan.name }
                }
            }
            // At most three resident graphs: short, regular and extended.
            // The last covers both long sentences and larger reference contexts.
            let plan = base.context <= 96 ? base : (manifest.ditFunctions.last(where: {
                $0.frames >= frames && $0.context >= context
            }) ?? base)
            return (plan, try ditModel(plan))
        }
        // An explicit preload can reselect the short plan after a longer reply.
        // During generation, only promote to wider frame counts or the full
        // graph. Keep one specialization resident even for alternating inputs.
        if base.name == "dit", !compactPlans.isEmpty, preparing || !useBasePlan {
            let active = compactPlans.first { plan in
                cached["dit"]?.contains { $0.name == plan.name } == true
            }
            let minimum = preparing ? frames : max(frames, active?.frames ?? 0)
            let choice = compactPlans.first { $0.frames >= minimum && $0.context >= context }
            if choice?.name != active?.name {
                cached["dit"]?.removeAll { $0.name == active?.name || $0.name == base.name }
            }
            if let choice {
                do {
                    let model = try ditModel(choice)
                    useBasePlan = false
                    return (choice, model)
                } catch {
                    try Task.checkCancellation()
                    compactPlans.removeAll { $0.name == choice.name }
                }
            }
            useBasePlan = true
        }
        return (base, try ditModel(base))
    }

    @available(iOS 18.0, *)
    func ditModel(_ function: TrialModelManifest.Function) throws -> MLModel {
        let name = function.name
        // Prefer ANE for INT8, including optional short plans. Keep the wide
        // FP16 plans on GPU to limit the on-device compilation cache.
        let loaded: MLModel
        if function.context == 96 || manifest.isINT8 {
            do {
                loaded = try model(name, units: .cpuAndNeuralEngine, slot: "dit")
            } catch {
                try Task.checkCancellation()
                #if TRIAL_SELF_TEST
                print("Irodori ANE load failed: \(error.localizedDescription)")
                #endif
                loaded = try model(name, units: .cpuAndGPU, slot: "dit")
            }
        } else {
            loaded = try model(name, units: .cpuAndGPU, slot: "dit")
        }
        if loaded.configuration.computeUnits == .cpuAndNeuralEngine { usedANE = true }
        else { usedGPU = true }
        return loaded
    }

    func model(_ name: String, units: MLComputeUnits, function: String? = nil, slot: String? = nil) throws -> MLModel {
        try Task.checkCancellation()
        var entries = slot.flatMap { cached[$0] } ?? []
        if let slot, let index = entries.firstIndex(where: { $0.name == name && $0.function == function }) {
            let hit = entries.remove(at: index)
            entries.append(hit)
            cached[slot] = entries
            return hit.model
        }
        if let slot {
            // Keep the common short and normal shapes ready without retaining every specialization.
            let keepThird = slot == "dit" && distillation?.accelerated == true && (distillation?.compactMemory != true || !compactPlans.isEmpty)
            let limit = slot == "pad" ? padWidths.count
                : ((keepThird || slot == "decoder1" || slot == "decoder2") ? 3 : 2)
            if entries.count >= limit { entries.removeFirst() }
            cached[slot] = entries
        }
        let start = monotonicMS()
        defer { loadMS += monotonicMS() - start }
        let config = MLModelConfiguration()
        config.computeUnits = units
        if let function {
            guard #available(iOS 18.0, macOS 15.0, *) else { throw IrodoriV5Error.model("Irodori v5にはiOS 18以降が必要です。") }
            config.functionName = function
        }
        let filename = name + ".mlmodelc"
        let candidate = componentOverrides?.appendingPathComponent(filename)
        let url: URL
        if let pad = padded[name] {
            url = pad
        } else if name == "exact384", let flexibleURL {
            url = flexibleURL
        } else if let directory = distillation?.generatorDirectory,
           name.hasPrefix("dit") || name.hasSuffix("-condition") || name == "text-speed" || name == "duration-speed" {
            url = directory.appendingPathComponent(filename)
        } else if let ext = distillation, name == ext.decoder.filename, let directory = ext.decoderDirectory {
            url = directory
        } else {
            url = candidate.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
                ?? root.appendingPathComponent(filename)
        }
        let model: MLModel
        #if TRIAL_SELF_TEST
        print("Irodori Core ML load \(name) \(function ?? "main") \(units.rawValue)")
        #endif
        do {
            model = try MLModel(contentsOf: url, configuration: config)
        } catch {
            let label = function.map { "\(name)/\($0)" } ?? name
            throw IrodoriV5Error.model("\(label) のロードに失敗しました。\(error.localizedDescription)")
        }
        if let slot {
            entries.append(Entry(name: name, function: function, model: model))
            cached[slot] = entries
        }
        #if TRIAL_SELF_TEST
        print("Irodori Core ML ready \(name) \(function ?? "main")")
        #endif
        try Task.checkCancellation()
        return model
    }
}

@available(iOS 18.0, *)
func trialArray(_ shape: [Int], _ type: MLMultiArrayDataType = .float16) throws -> MLMultiArray {
    try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: type)
}

@available(iOS 18.0, *)
func halfArray(_ shape: [Int], values: [Float16]) throws -> MLMultiArray {
    let array = try trialArray(shape)
    guard array.count == values.count else { throw IrodoriV5Error.model("モデル入力のサイズが一致しません。") }
    if !values.isEmpty {
        values.withUnsafeBytes { source in
            _ = memcpy(array.dataPointer, source.baseAddress!, source.count)
        }
    }
    return array
}

@available(iOS 18.0, *)
func floatArray(_ shape: [Int], values: [Float]) throws -> MLMultiArray {
    let array = try trialArray(shape, .float32)
    guard array.count == values.count else { throw IrodoriV5Error.model("モデル入力のサイズが一致しません。") }
    if !values.isEmpty {
        values.withUnsafeBytes { source in
            _ = memcpy(array.dataPointer, source.baseAddress!, source.count)
        }
    }
    return array
}

func trialProvider(_ arrays: [String: MLMultiArray]) throws -> MLDictionaryFeatureProvider {
    try MLDictionaryFeatureProvider(dictionary: arrays.mapValues { MLFeatureValue(multiArray: $0) })
}

func trialOutput(_ output: MLFeatureProvider, name: String) throws -> MLMultiArray {
    guard let array = output.featureValue(for: name)?.multiArrayValue else {
        throw IrodoriV5Error.model("モデルの出力 \(name) を読み取れません。")
    }
    return array
}

@available(iOS 18.0, *)
struct TrialCondition {
    // A small identity allows derived values to be cached without retaining tensors.
    let id = UUID()
    let tokens: Int
    let state: [Float]
    let keys: Attention
    let values: Attention

    init(prediction: MLFeatureProvider, tokens: Int) throws {
        self.tokens = tokens
        let encoded = try trialOutput(prediction, name: "state_workaround")
        let shape = encoded.shape.map(\.intValue)
        let strides = encoded.strides.map(\.intValue)
        guard encoded.dataType == .float16, shape.count == 2 || shape.count == 3, shape[0] == 1,
              let columns = shape.last, columns > 0, shape.count == 2 || shape[1] >= tokens else {
            throw IrodoriV5Error.model("音声条件の特徴を読み取れませんでした。")
        }
        let rows = shape.count == 2 ? 1 : tokens
        let source = encoded.dataPointer.assumingMemoryBound(to: Float16.self)
        let rowStride = strides[strides.count - 2]
        let columnStride = strides[strides.count - 1]
        if columnStride == 1 && rowStride == columns {
            state = (0..<(rows * columns)).map { Float(source[$0]) }
        } else {
            state = (0..<(rows * columns)).map { index in
                Float(source[index / columns * rowStride + index % columns * columnStride])
            }
        }
        keys = try Attention(trialOutput(prediction, name: "keys"), tokens: tokens)
        values = try Attention(trialOutput(prediction, name: "values"), tokens: tokens)
    }

    // Keep the encoder output alive through the synchronous DiT input copy.
    // Wide reference tensors are compacted once to avoid retaining unused rows.
    struct Attention {
        private let data: MLMultiArray
        private let strides: [Int]
        private let tokens: Int

        init(_ array: MLMultiArray, tokens: Int) throws {
            let shape = array.shape.map(\.intValue)
            guard array.dataType == .float16, shape.count == 4, shape[0] == 12,
                  shape[1] == 20, tokens > 0, shape[2] >= tokens, shape[3] == 64 else {
                throw IrodoriV5Error.model("音声条件のモデル出力が一致しません。")
            }
            self.tokens = tokens
            let sourceStrides = array.strides.map(\.intValue)
            if shape[2] > 64 && shape[2] > tokens * 2 {
                let compact = try trialArray([12,20,tokens,64])
                Self.copy(array, strides: sourceStrides, tokens: tokens, into: compact, width: tokens, offset: 0)
                data = compact
                strides = compact.strides.map(\.intValue)
            } else {
                data = array
                strides = sourceStrides
            }
        }

        func copy(into output: MLMultiArray, width: Int, offset: Int) {
            Self.copy(data, strides: strides, tokens: tokens, into: output, width: width, offset: offset)
        }

        private static func copy(_ data: MLMultiArray, strides: [Int], tokens: Int,
                                 into output: MLMultiArray, width: Int, offset: Int) {
            let start = data.dataPointer.assumingMemoryBound(to: Float16.self)
            let base = output.dataPointer.assumingMemoryBound(to: Float16.self) + offset * 64
            for layer in 0..<12 {
                for head in 0..<20 {
                    let source = start + layer * strides[0] + head * strides[1]
                    let target = base + (layer * 20 + head) * width * 64
                    if strides[2] == 64 && strides[3] == 1 {
                        target.update(from: source, count: tokens * 64)
                    } else {
                        for token in 0..<tokens {
                            let row = source + token * strides[2]
                            if strides[3] == 1 {
                                (target + token * 64).update(from: row, count: 64)
                            } else {
                                for c in 0..<64 { target[token * 64 + c] = row[c * strides[3]] }
                            }
                        }
                    }
                }
            }
        }
    }
}

@available(iOS 18.0, *)
struct TrialEmbeddings {
    static let slots = 32
    private let table: Data
    private let rowWidth = 768

    init(url: URL) throws {
        table = try Data(contentsOf: url, options: .alwaysMapped)
        guard !table.isEmpty, table.count.isMultiple(of: rowWidth * 2) else {
            throw IrodoriV5Error.model("埋め込みテーブルを読み取れません。")
        }
    }

    func encode(_ ids: [Int], with model: MLModel, slots: Int = Self.slots) throws -> TrialCondition {
        let rowBytes = rowWidth * MemoryLayout<Float16>.stride
        guard ids.count > 1, ids.count <= slots,
              ids.allSatisfy({ (0..<(table.count / rowBytes)).contains($0) }) else {
            throw IrodoriV5Error.input("入力を\(slots)トークン以内に短くしてください。")
        }
        let embeddings = try trialArray([1, slots, rowWidth])
        memset(embeddings.dataPointer, 0, embeddings.count * 2)
        table.withUnsafeBytes { source in
            for (row, token) in ids.enumerated() {
                memcpy(embeddings.dataPointer + row * rowBytes, source.baseAddress! + token * rowBytes, rowBytes)
            }
        }
        var mask = [Float16](repeating: 0, count: slots)
        for index in ids.indices { mask[index] = 1 }
        let maskArray = try halfArray([1, slots], values: mask)
        let result = try model.prediction(from: trialProvider(["embeddings": embeddings, "mask": maskArray]))
        return try TrialCondition(prediction: result, tokens: ids.count)
    }
}
#endif
