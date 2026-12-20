/// Work performed while preparing the first speech segment.
public enum IrodoriV5PreloadStage: Sendable, Equatable {
    case preparing, reference, style, text, generation, decoder(Int)
}

#if arch(arm64)
import CoreML
import Foundation

@available(iOS 18.0, *)
private final class TrialSession {
    struct ReferenceFile: Equatable {
        let url: URL
        let modified: Date?
        let bytes: Int?
    }

    let models: TrialModels
    let decoder: TrialDecoder
    let tokenizer: V5PlainTextTokenizer
    let textEmbeddings: TrialEmbeddings
    let dit: TrialDiT
    let lengthPredictor: TrialDuration
    private var checkedDurationModel = false
    private var lastDuration: (text: UUID, speaker: UUID?, style: UUID?, frames: Int)?
    var styleEmbeddings: TrialEmbeddings?
    // Keep a single condition, including inputs using the 64-token encoder.
    // Token IDs include delivery tags. Seed, style and voice are applied later.
    var lastText: (ids: [Int], condition: TrialCondition)?
    var styleCache: (String, TrialCondition)?
    var referenceCache: (ReferenceFile, TrialCondition)?

    init(modelDirectory: URL, componentOverrides: URL?, conversation: Bool, useWideDecoder: Bool,
         distillation: IrodoriV5Distillation?) throws {
        // Defer DiT loading until the requested frame and token counts are known.
        models = try TrialModels(root: modelDirectory, componentOverrides: componentOverrides,
                                 useCompactPlans: useWideDecoder, distillation: distillation)
        decoder = TrialDecoder(models: models, conversation: conversation, useWideDecoder: useWideDecoder)
        tokenizer = try V5PlainTextTokenizer(url: modelDirectory.appendingPathComponent("tokenizer.json"))
        textEmbeddings = try TrialEmbeddings(url: modelDirectory.appendingPathComponent("text-embeddings.f2"))
        dit = try TrialDiT(models: models)
        lengthPredictor = try TrialDuration(url: modelDirectory.appendingPathComponent("duration-weights.f32"))
    }

    private var primed = false

    func primeFastModels() throws {
        guard !primed, models.distillation?.fastText == true else { return }
        // A load alone can leave compilation and buffer setup to the first prediction.
        // Exercise each shape once. Do not cache a draft, change the seed, or emit audio.
        let ids = try tokenizer.encode("はい。", delivery: .plain)
        for slots in (models.distillation?.compactMemory == true ? [64] : [32, 64]) {
            try Task.checkCancellation()
            try autoreleasepool {
                let model = try models.model("text-speed", units: .cpuAndNeuralEngine,
                                             function: slots == 64 ? "text64" : nil, slot: "text")
                _ = try textEmbeddings.encode(ids, with: model, slots: slots)
            }
        }
        try dit.primeShapes()
        primed = true
    }

    private var primedMF = false

    func primeMFForFastDecoder() throws {
        guard !primedMF, models.distillation == nil,
              models.manifest.ditFunctions.contains(where: { $0.frames >= 256 }) else { return }
        // MF shares two resident DiT slots. Warm both lengths on explicit preload
        // so a short warmup doesn't leave the first long utterance to compile.
        try dit.primeShapes()
        primedMF = true
    }

    func text(_ prompt: String, delivery: V5Delivery) throws -> TrialCondition {
        let ids = try tokenizer.encode(prompt, delivery: delivery)
        if let lastText, lastText.ids == ids { return lastText.condition }
        lastText = nil
        // The 64-token encoder also handles short prompts without a second resident model.
        let fast = models.distillation?.fastText == true
        let wide = models.manifest.textTokenCapacity == 64 &&
            ((fast && models.distillation?.compactMemory == true) || ids.count > TrialEmbeddings.slots)
        let model = try models.model(fast ? "text-speed" : "text-condition",
                                     units: fast ? .cpuAndNeuralEngine : .cpuOnly,
                                     function: wide ? "text64" : nil, slot: "text")
        let encoded = try textEmbeddings.encode(ids, with: model, slots: wide ? 64 : TrialEmbeddings.slots)
        if !wide || models.distillation?.accelerated == true { lastText = (ids, encoded) }
        return encoded
    }

    func style(_ instruction: String) throws -> TrialCondition? {
        let caption = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !caption.isEmpty else { return nil }
        if let styleCache, styleCache.0 == caption { return styleCache.1 }
        if styleEmbeddings == nil {
            styleEmbeddings = try TrialEmbeddings(url: models.root.appendingPathComponent("style-embeddings.f2"))
        }
        let ids = tokenizer.encode("Style: " + caption)
        guard ids.count <= TrialEmbeddings.slots else { throw IrodoriV5Error.input("話し方の指定を短くしてください。") }
        let model = try models.model("style-condition", units: .cpuOnly, slot: "style")
        let condition = try styleEmbeddings!.encode(ids, with: model)
        styleCache = (caption, condition)
        return condition
    }

    func reference(_ url: URL) throws -> TrialCondition {
        let properties = try url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let key = ReferenceFile(url: url.standardizedFileURL, modified: properties.contentModificationDate,
                                bytes: properties.fileSize)
        if let referenceCache, referenceCache.0 == key { return referenceCache.1 }
        let waveform = try IrodoriV5Audio.readReference(url).samples
        let condition = try speaker(waveform)
        referenceCache = (key, condition)
        return condition
    }

    private func speaker(_ waveform: [Float]) throws -> TrialCondition {
        let rms = sqrt(waveform.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(waveform.count))
        let peak = waveform.reduce(Float.zero) { max($0, abs($1)) }
        let gain = Float(min(pow(10, -16.0 / 20) / rms, 1 / Double(peak)))
        let patchSlots = 188
        // The reference condition itself stays cached. Leave room for the
        // language model once the two one-shot encoders have finished.
        let ephemeral = decoder.conversation || models.distillation?.compactMemory == true
        let codec = try models.model("dacvae_encode_stats", units: .cpuOnly,
                                     slot: ephemeral ? nil : "referenceCodec")
        var input = [Float16](repeating: 0, count: patchSlots * 128)

        func encode(_ samples: Range<Int>, discard: Int, keep: Int, offset: Int) throws -> Int {
            try autoreleasepool {
                let audio = waveform[samples].map { $0 * gain }
                let array = try floatArray([1, 1, audio.count], values: audio)
                let stats = try trialOutput(codec.prediction(from: trialProvider(["waveform": array])), name: "out_0")
                let shape = stats.shape.map(\.intValue)
                guard stats.dataType == .float32, shape.count == 3, shape[0] == 1, shape[1] == 32,
                      shape[2] >= discard else {
                    throw IrodoriV5Error.model("参照音声の特徴を作れませんでした。")
                }
                let count = min(keep, shape[2] - discard)
                let strides = stats.strides.map(\.intValue)
                let source = stats.dataPointer.assumingMemoryBound(to: Float.self)
                for frame in 0..<count {
                    for channel in 0..<32 {
                        input[(offset + frame) * 32 + channel] = Float16(source[channel * strides[1] + (discard + frame) * strides[2]])
                    }
                }
                return count
            }
        }

        let hop = 1920
        let total = (waveform.count + hop - 1) / hop
        guard total > 0, total <= patchSlots * 4 else { throw IrodoriV5Error.input("参照音声を30秒以内にしてください。") }
        var frames = 0
        if waveform.count <= 6 * IrodoriV5Audio.sampleRate {
            frames = try encode(0..<waveform.count, discard: 0, keep: total, offset: 0)
        } else {
            // Eight codec frames cover the measured convolution context on both sides.
            let overlap = 8
            let tile = 96
            let step = tile - 2 * overlap
            for start in stride(from: 0, to: total, by: step) {
                try Task.checkCancellation()
                let origin = max(0, min(start - overlap, total - tile))
                let end = min(waveform.count, (origin + tile) * hop)
                let count = try encode((origin * hop)..<end, discard: start - origin,
                                       keep: min(step, total - start), offset: start)
                guard count == min(step, total - start) || start + step >= total else {
                    throw IrodoriV5Error.model("参照音声の特徴を結合できませんでした。")
                }
                frames = start + count
            }
        }
        guard frames > 0 else { throw IrodoriV5Error.input("声が入った参照音声を選んでください。") }
        let patches = (frames + 3) / 4
        let flags: [Float16] = (0..<patchSlots).map { $0 < patches ? 1 : 0 }
        let encoder = try models.model("speaker-condition", units: .cpuOnly,
                                       slot: ephemeral ? nil : "speaker")
        let result = try encoder.prediction(from: trialProvider([
            "patches": halfArray([1, patchSlots, 128], values: input),
            "mask": halfArray([1, patchSlots], values: flags),
        ]))
        return try TrialCondition(prediction: result, tokens: patches + 1)
    }

    func duration(text: TrialCondition, speaker: TrialCondition?, style: TrialCondition?) throws -> Int {
        // The seed affects the noise, never the duration predictor.
        if let lastDuration, lastDuration.text == text.id,
           lastDuration.speaker == speaker?.id, lastDuration.style == style?.id {
            return lastDuration.frames
        }
        if !checkedDurationModel, models.distillation?.fastText == true {
            let url = models.ditDirectory.appendingPathComponent("duration-speed.mlmodelc/model.mil")
            if FileManager.default.fileExists(atPath: url.path),
               let model = try? models.model("duration-speed", units: .cpuAndNeuralEngine, slot: "duration") {
                lengthPredictor.install(model)
            }
            try Task.checkCancellation()
            checkedDurationModel = true
        }
        let frames = Double(try lengthPredictor.predict(text: text, speaker: speaker, style: style))
        guard frames.isFinite, frames >= 0 else { throw IrodoriV5Error.model("音声の長さを予測できませんでした。") }
        let maxFrames = models.manifest.ditFunctions.map(\.frames).max() ?? 256
        guard frames.rounded(.toNearestOrEven) <= Double(maxFrames) else {
            throw IrodoriV5Error.durationLimit(maxFrames)
        }
        let count = max(13, Int(frames.rounded(.toNearestOrEven)))
        lastDuration = (text.id, speaker?.id, style?.id, count)
        return count
    }

}

/// One reusable, serialized Core ML session for an installed v5 Small MF bundle.
@available(iOS 18.0, macOS 15.0, *)
public actor IrodoriV5Engine {
    public let modelDirectory: URL
    private var decoderRoot: URL?
    private let library: IrodoriV5ReferenceLibrary?
    private let componentOverrides: URL?
    private let conversation: Bool
    private let useWideDecoder: Bool
    private let distillation: IrodoriV5Distillation?
    private var session: TrialSession?

    /// On iOS, useWideDecoder enables wider INT8 decoder windows and uses
    /// smaller DiT plans when available. A new input size may need a first load.
    public init(modelDirectory: URL, referenceLibrary: IrodoriV5ReferenceLibrary? = nil,
                useWideDecoder: Bool = false) {
        self.init(modelDirectory: modelDirectory, referenceLibrary: referenceLibrary,
                  useWideDecoder: useWideDecoder, distillation: nil)
    }

    /// An explicit configuration takes precedence over standalone model detection.
    public init(modelDirectory: URL, referenceLibrary: IrodoriV5ReferenceLibrary? = nil,
                useWideDecoder: Bool = false, distillation: IrodoriV5Distillation?) {
        self.init(modelDirectory: modelDirectory, referenceLibrary: referenceLibrary,
                  useWideDecoder: useWideDecoder, distillation: distillation, decoderStore: nil)
    }

    /// Pass a separate store when the base model was installed manually.
    public init(modelDirectory: URL, referenceLibrary: IrodoriV5ReferenceLibrary? = nil,
                useWideDecoder: Bool = false, distillation: IrodoriV5Distillation? = nil,
                decoderStore: IrodoriV5ModelStore?) {
        self.decoderRoot = decoderStore?.directory
        self.modelDirectory = modelDirectory
        self.library = referenceLibrary
        self.componentOverrides = nil
        self.conversation = false
        self.useWideDecoder = useWideDecoder
        self.distillation = distillation ?? .standalonePDD2(at: modelDirectory)
    }

    init(modelDirectory: URL, componentOverrides: URL?, conversation: Bool = false) {
        self.modelDirectory = modelDirectory
        self.library = nil
        self.componentOverrides = componentOverrides
        self.conversation = conversation
        self.useWideDecoder = false
        self.distillation = nil
    }

    private func getSession() throws -> TrialSession {
        if let session { return session }
        let loaded = try TrialSession(modelDirectory: modelDirectory, componentOverrides: componentOverrides,
                                      conversation: conversation, useWideDecoder: useWideDecoder,
                                      distillation: distillation)
        session = loaded
        return loaded
    }

    /// Prepare the first segment of a draft in an existing accelerated session.
    /// No diffusion steps, audio decoding, or sampling happen while editing.
    public func prepareInput(_ request: IrodoriV5Request) throws {
        guard distillation?.accelerated == true, let session else { return }
        try Task.checkCancellation()
        let delivery: V5Delivery = IrodoriV5Markup.matches(in: request.text).isEmpty ? .plain : .markup
        let speaker = try autoreleasepool { try request.referenceURL.map { try session.reference($0) } }
        try Task.checkCancellation()
        let style = try autoreleasepool { try session.style(request.style) }
        let extra = (speaker?.tokens ?? 0) + (style?.tokens ?? 0)
        let manifest = session.models.manifest
        let capacity = min(manifest.textTokenCapacity ?? TrialEmbeddings.slots,
                           (manifest.ditFunctions.map(\.context).max() ?? 96) - extra)
        guard var part = try session.tokenizer.chunks(request.text, tokenLimit: capacity, delivery: delivery).first else { return }
        while true {
            try Task.checkCancellation()
            let text = try autoreleasepool { try session.text(part, delivery: delivery) }
            let frames: Int
            do {
                frames = try session.duration(text: text, speaker: speaker, style: style)
            } catch IrodoriV5Error.durationLimit where part.count > 1 {
                let halves = try V5PlainTextTokenizer.shorterParts(part, delivery: delivery)
                guard halves.count == 2, halves[0].count < part.count else { return }
                part = halves[0]
                continue
            }
            try Task.checkCancellation()
            let (shape, _) = try session.models.selectDiT(frames: frames, context: text.tokens + extra, preparing: false)
            try Task.checkCancellation()
            try session.dit.prepareContext([text, speaker, style].compactMap { $0 }, width: shape.context)
            return
        }
    }

    public func preload(_ request: IrodoriV5Request) throws -> IrodoriV5Metrics {
        // Warm the same shape, decoder functions and reference cache used on Generate.
        try synthesize(request, retainAudio: false).metrics
    }

    /// Prepare one segment without walking through an entire document.
    /// Subsequent calls to synthesize still generate every segment.
    public func preloadFirstSegment(_ request: IrodoriV5Request,
                                    progress: @Sendable @escaping (IrodoriV5PreloadStage) -> Void) throws -> IrodoriV5Metrics {
        try synthesize(request, retainAudio: false, firstSegmentProgress: progress).metrics
    }

    public func synthesize(_ request: IrodoriV5Request) throws -> IrodoriV5Result {
        try synthesize(request, retainAudio: true)
    }

    private func synthesize(_ request: IrodoriV5Request, retainAudio: Bool,
                            firstSegmentProgress: (@Sendable (IrodoriV5PreloadStage) -> Void)? = nil) throws -> IrodoriV5Result {
        let delivery: V5Delivery = IrodoriV5Markup.matches(in: request.text).isEmpty ? .plain : .markup
        return try synthesize(text: request.text, style: request.style, seed: request.seed, referenceURL: request.referenceURL,
                              delivery: delivery, splitLongText: true, retainAudio: retainAudio,
                              decoder: request.decoder,
                              firstSegmentProgress: firstSegmentProgress)
    }

    /// Releases the session and all cached conditioning before replacing or removing its files.
    public func unload() { session = nil }

    func textChunks(_ text: String, delivery: V5Delivery = .plain) throws -> (parts: [String], loadMS: Double) {
        let cold = session == nil
        let start = monotonicMS()
        let session = try getSession()
        let loadMS = cold ? monotonicMS() - start : 0
        return (try session.tokenizer.chunks(text, tokenLimit: TrialEmbeddings.slots, delivery: delivery), loadMS)
    }

    func prepareReference(at url: URL?) throws {
        guard let url else { session?.referenceCache = nil; return }
        let session = try getSession()
        _ = try autoreleasepool { try session.reference(url) }
    }

    func prepareConversationWindows() throws {
        try getSession().decoder.prepareConversationWindows()
    }

    func synthesize(text prompt: String, style instruction: String, seed: UInt32, referenceURL: URL?,
                    delivery: V5Delivery = .plain) throws -> IrodoriV5Result {
        try synthesize(text: prompt, style: instruction, seed: seed, referenceURL: referenceURL,
                       delivery: delivery, splitLongText: false, retainAudio: true)
    }

    private func synthesize(text prompt: String, style instruction: String, seed: UInt32, referenceURL: URL?,
                            delivery: V5Delivery = .plain,
                            splitLongText: Bool, retainAudio: Bool, decoder: IrodoriV5Decoder = .standard,
                            firstSegmentProgress: (@Sendable (IrodoriV5PreloadStage) -> Void)? = nil) throws -> IrodoriV5Result {
        try Task.checkCancellation()
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw IrodoriV5Error.input("読み上げる文章を入力してください。")
        }
        let start = monotonicMS()
        firstSegmentProgress?(.preparing)
        let memory = MemorySampler()
        let needsSetup = session == nil
        let session = try getSession()
        let setupMS = needsSetup ? monotonicMS() - start : 0
        session.models.resetLoadTimer()

        func measure<T>(_ elapsed: inout Double, _ body: () throws -> T) rethrows -> T {
            let started = monotonicMS()
            let loaded = session.models.loadMS
            defer { elapsed += max(0, monotonicMS() - started - (session.models.loadMS - loaded)) }
            return try body()
        }

        var referenceMS = 0.0
        var textMS = 0.0
        var styleMS = 0.0
        var durationMS = 0.0
        var ditMS = 0.0
        var decoderMS = 0.0
        let useFastDecoder = decoder != .standard
        let rate = useFastDecoder ? 24_000 : IrodoriV5Audio.sampleRate
        try Task.checkCancellation()
        if !retainAudio, distillation?.accelerated == true {
            // Load each shape once on explicit preload. Do not sample any draft audio.
            firstSegmentProgress?(.generation)
            if distillation?.fastText == true {
                try session.primeFastModels()
            } else {
                for width in [64, 128, 256] {
                    try Task.checkCancellation()
                    _ = try session.models.selectDiT(frames: width, context: 1, preparing: true)
                }
            }
        }
        if !retainAudio && useFastDecoder && distillation == nil && !useWideDecoder {
            firstSegmentProgress?(.generation)
            try session.primeMFForFastDecoder()
        }
        if referenceURL != nil { firstSegmentProgress?(.reference) }
        let speaker = try measure(&referenceMS) {
            try autoreleasepool { try referenceURL.map { try session.reference($0) } }
        }
        try Task.checkCancellation()
        if !instruction.isEmpty { firstSegmentProgress?(.style) }
        let style = try measure(&styleMS) {
            try autoreleasepool { try session.style(instruction) }
        }
        try Task.checkCancellation()
        firstSegmentProgress?(.text)
        let maximumContext = session.models.manifest.ditFunctions.map(\.context).max() ?? 96
        let capacity = min(session.models.manifest.textTokenCapacity ?? TrialEmbeddings.slots,
                           maximumContext - (speaker?.tokens ?? 0) - (style?.tokens ?? 0))
        var pending = try measure(&textMS) {
            splitLongText ? Array(try session.tokenizer.chunks(prompt, tokenLimit: capacity, delivery: delivery).reversed()) : [prompt]
        }

        var segments = 0
        var longestTextTokens = 0
        var latentFrames = 0
        var sampleCount = 0
        var samples: [Float] = []
        while let part = pending.popLast() {
            try Task.checkCancellation()
            let text = try measure(&textMS) { try autoreleasepool { try session.text(part, delivery: delivery) } }
            let frames: Int
            do {
                frames = try measure(&durationMS) { try session.duration(text: text, speaker: speaker, style: style) }
            } catch IrodoriV5Error.durationLimit(let limit) where splitLongText && part.count > 1 {
                let shorter = try V5PlainTextTokenizer.shorterParts(part, delivery: delivery)
                guard shorter.count == 2 else { throw IrodoriV5Error.durationLimit(limit) }
                for piece in shorter.reversed() {
                    // A split can reintroduce a delivery tag or separate a long Unigram piece.
                    pending += try session.tokenizer.chunks(piece, tokenLimit: capacity, delivery: delivery).reversed()
                }
                continue
            }
            let conditions = [text, speaker, style].compactMap { $0 }
            try Task.checkCancellation()
            firstSegmentProgress?(.generation)
            let latents = try measure(&ditMS) {
                try autoreleasepool { try session.dit.generate(frames: frames, seed: seed, conditions: conditions,
                                                          preparing: !retainAudio && segments == 0) }
            }
            try measure(&decoderMS) {
                if !useFastDecoder && !retainAudio && segments == 0 && session.models.hasPads {
                    firstSegmentProgress?(.decoder(0))
                    try session.decoder.preparePads()
                }
                let decoded = try autoreleasepool { () throws -> [Float] in
                    if useFastDecoder {
                        firstSegmentProgress?(.decoder(0))
                        return try session.models.fastDecoder(root: decoderRoot ?? modelDirectory.deletingLastPathComponent()).render(latents)
                    }
                    return try session.decoder.render(latents, progress: firstSegmentProgress)
                }
                let segment = decoded.prefix(TrialDiT.trimmedFrames(latents) * (rate / 25))
                guard !segment.isEmpty, segment.allSatisfy(\.isFinite) else {
                    throw IrodoriV5Error.model("有効な音声を生成できませんでした。")
                }
                sampleCount += segment.count
                if retainAudio { samples.append(contentsOf: segment) }
            }
            segments += 1
            longestTextTokens = max(longestTextTokens, text.tokens)
            latentFrames += frames
            if firstSegmentProgress != nil { break }
        }
        try Task.checkCancellation()
        let load = setupMS + session.models.loadMS
        let synthesis = max(0, monotonicMS() - start - load)
        let metrics = IrodoriV5Metrics(audioSeconds: Double(sampleCount) / Double(rate),
            synthesisMS: synthesis, loadMS: load, referenceMS: referenceMS,
            textMS: textMS, styleMS: styleMS, durationMS: durationMS, ditMS: ditMS, decoderMS: decoderMS,
            memory: memory.finish(), segments: segments, longestTextTokens: longestTextTokens, latentFrames: latentFrames,
            ditComputeUnits: session.models.ditComputeUnits,
            flexibleDecoderUsed: session.models.usedFlexibleDecoder)
        return IrodoriV5Result(samples: samples, seed: seed, metrics: metrics, sampleRate: rate)
    }

    public func importReference(from url: URL) throws -> (IrodoriV5Reference, Bool) {
        let audio = try IrodoriV5Audio.readReference(url)
        let item = try saveReference(samples: audio.samples, title: url.deletingPathExtension().lastPathComponent,
                                     origin: .imported, seed: nil, style: nil)
        return (item, audio.clipped)
    }

    public func saveReference(samples: [Float], title: String, origin: IrodoriV5Reference.Origin,
                       seed: UInt32?, style: String?) throws -> IrodoriV5Reference {
        guard let library else { throw IrodoriV5Error.model("参照音声の保存先がありません。") }
        try IrodoriV5Audio.validateReference(samples)
        let session = try getSession()
        let item = try library.add(samples: samples, title: title, origin: origin, seed: seed, style: style)
        do {
            _ = try autoreleasepool { try session.reference(library.url(for: item)) }
            return item
        } catch {
            try? library.remove(item)
            throw error
        }
    }

    /// Read a generated 24 kHz WAV at the encoder's 48 kHz rate, preserving its provenance.
    public func saveGeneratedReference(from url: URL, title: String, seed: UInt32, style: String?) throws -> IrodoriV5Reference {
        let audio = try IrodoriV5Audio.readReference(url)
        return try saveReference(samples: audio.samples, title: title, origin: .generated, seed: seed, style: style)
    }

    public func removeReference(_ reference: IrodoriV5Reference) throws {
        guard let library else { throw IrodoriV5Error.model("参照音声の保存先がありません。") }
        try library.remove(reference)
        if session?.referenceCache?.0.url == library.url(for: reference).standardizedFileURL { session?.referenceCache = nil }
    }
}
#else
import Foundation

// Keep the API available when a host app also builds an Intel slice.
@available(iOS 18.0, macOS 15.0, *)
public actor IrodoriV5Engine {
    public let modelDirectory: URL
    private var decoderRoot: URL?

    /// On iOS, useWideDecoder enables wider INT8 decoder windows and uses
    /// smaller DiT plans when available. A new input size may need a first load.
    public init(modelDirectory: URL, referenceLibrary: IrodoriV5ReferenceLibrary? = nil,
                useWideDecoder: Bool = false) {
        self.init(modelDirectory: modelDirectory, referenceLibrary: referenceLibrary,
                  useWideDecoder: useWideDecoder, distillation: nil)
    }

    /// An explicit configuration takes precedence over standalone model detection.
    public init(modelDirectory: URL, referenceLibrary: IrodoriV5ReferenceLibrary? = nil,
                useWideDecoder: Bool = false, distillation: IrodoriV5Distillation?) {
        self.init(modelDirectory: modelDirectory, referenceLibrary: referenceLibrary,
                  useWideDecoder: useWideDecoder, distillation: distillation, decoderStore: nil)
    }

    /// Pass a separate store when the base model was installed manually.
    public init(modelDirectory: URL, referenceLibrary: IrodoriV5ReferenceLibrary? = nil,
                useWideDecoder: Bool = false, distillation: IrodoriV5Distillation? = nil,
                decoderStore: IrodoriV5ModelStore?) {
        self.decoderRoot = decoderStore?.directory
        self.modelDirectory = modelDirectory
    }

    private var unsupported: IrodoriV5Error { .model("Irodori v5 の実行には Apple Silicon が必要です。") }

    public func preloadFirstSegment(_ request: IrodoriV5Request,
                                    progress: @Sendable @escaping (IrodoriV5PreloadStage) -> Void) throws -> IrodoriV5Metrics { throw unsupported }
    public func prepareInput(_ request: IrodoriV5Request) throws { throw unsupported }
    public func preload(_ request: IrodoriV5Request) throws -> IrodoriV5Metrics { throw unsupported }
    public func synthesize(_ request: IrodoriV5Request) throws -> IrodoriV5Result { throw unsupported }
    public func unload() {}
    public func importReference(from url: URL) throws -> (IrodoriV5Reference, Bool) { throw unsupported }
    public func saveReference(samples: [Float], title: String, origin: IrodoriV5Reference.Origin,
                              seed: UInt32?, style: String?) throws -> IrodoriV5Reference { throw unsupported }
    public func saveGeneratedReference(from url: URL, title: String, seed: UInt32, style: String?) throws -> IrodoriV5Reference { throw unsupported }
    public func removeReference(_ reference: IrodoriV5Reference) throws { throw unsupported }
}
#endif
