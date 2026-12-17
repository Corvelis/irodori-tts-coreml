import IrodoriTTSV5
import AVFoundation
import SwiftUI

struct SynthesisHistory {
    struct Summary {
        let count: Int
        let belowTarget: Int
        let median: Double
        let p95: Double

        init?(_ values: [Double]) {
            guard !values.isEmpty else { return nil }
            let sorted = values.sorted()
            count = sorted.count
            belowTarget = sorted.prefix { $0 <= 0.02 }.count
            median = (sorted[(count - 1) / 2] + sorted[count / 2]) / 2
            p95 = sorted[(95 * count - 1) / 100] // nearest rank
        }
    }

    private var recent: [(rtf: Double, total: Double)] = []
    var synthesis: Summary? { Summary(recent.map(\.rtf)) }
    var includingLoad: Summary? { Summary(recent.map(\.total)) }

    mutating func record(rtf: Double, total: Double) {
        guard rtf.isFinite, total.isFinite else { return }
        if recent.count == 50 { recent.removeFirst() }
        recent.append((rtf, total))
    }
}

@MainActor
final class TrialViewModel: ObservableObject {
    struct Installation: Equatable {
        let url: URL
        let format: IrodoriV5ModelVariant
        let downloaded: Bool

        var standalone: Bool { format == .pdd2 }
        var label: String { standalone ? "PDD2" : "MF " + format.label }

        static func manual(in directory: URL) -> [Installation] {
            IrodoriV5ModelVariant.allCases.compactMap { expected in
                let url = directory.appendingPathComponent(expected.localFolder, isDirectory: true)
                guard let format = try? IrodoriV5ModelBundle.variant(at: url),
                      format == expected || (expected == .fp16 && format == .int8) else { return nil }
                return Installation(url: url, format: format, downloaded: false)
            }
        }
    }

    struct Clip {
        let result: IrodoriV5Result
        let url: URL
        let style: String
    }

    struct Preview {
        let label: String
        let seed: UInt32
        let url: URL
    }

    struct AlertMessage: Identifiable {
        let id = UUID()
        let text: String
    }

    static let defaultText = "今日はいい天気なので、近くの公園まで散歩に行きましょう。"
    static let defaultReference = "窓を開けると、気持ちのいい風が吹いてきました。"
    @Published var text = TrialViewModel.defaultText
    @Published var style = ""
    @Published var seed = "11"
    @Published private(set) var references: [IrodoriV5Reference] = []
    @Published private(set) var selectedReference: IrodoriV5Reference?
    @Published private(set) var currentClip: Clip?
    @Published private(set) var previousClip: Preview?
    @Published private(set) var candidate: Clip?
    @Published private(set) var metrics: IrodoriV5Metrics?
    @Published private(set) var measuringPreload = false
    @Published private(set) var history = SynthesisHistory()
    @Published private(set) var ready = false
    @Published private(set) var installations = [Installation]()
    @Published private(set) var activeModel: Installation?
    typealias Generator = IrodoriV5Distillation.Generator
    typealias Decoder = IrodoriV5Distillation.Decoder
    @Published private(set) var generators: [Generator] = [.mf]
    @Published private(set) var decoders: [Decoder] = [.original]
    @Published private(set) var generator: Generator = .mf
    @Published private(set) var decoder: Decoder = .original
    @Published private(set) var extensionBytes: UInt64?
    @Published private(set) var warmed = false
    @Published private(set) var preloadStarted: Date?
    private var draftTask: Task<Void, Never>?
    private var draftMS: Double?
    @Published private(set) var autoRender = UserDefaults.standard.bool(forKey: "trialAutoRender")
    @Published private(set) var renderReady = false
    @Published private(set) var usedDraft = false
    private var latest: (request: IrodoriV5Request, task: Task<IrodoriV5Result, Error>)?

    func setAutoRender(_ enabled: Bool) {
        guard !busy, autoRender != enabled else { return }
        autoRender = enabled
        UserDefaults.standard.set(enabled, forKey: "trialAutoRender")
        inputChanged()
    }

    private var hasSession = false
    @Published private(set) var lastDraftMS: Double?
    @Published private(set) var lastPlaybackMS: Double?
    private var preloadTask: Task<Void, Never>?
    private var preloadID: UUID?
    private var stageStarted = ContinuousClock.now
    #if os(iOS)
    private var previousIdleSetting = false
    #endif
    @Published private(set) var activity: String?
    @Published private(set) var status: String?
    @Published private(set) var currentBytes = IrodoriV5Memory.current()
    @Published private(set) var modelBytes: UInt64?
    @Published private(set) var freeBytes: UInt64?
    @Published private(set) var downloaded = [IrodoriV5ModelVariant: IrodoriV5InstalledModel]()
    @Published private(set) var partial = [IrodoriV5ModelVariant: UInt64]()
    @Published private(set) var manualFormats = Set<IrodoriV5ModelVariant>()
    @Published private(set) var downloading: IrodoriV5ModelVariant?
    @Published private(set) var downloadProgress: IrodoriV5DownloadProgress?
    @Published private(set) var storageMessage: String?
    @Published private(set) var playing: URL?
    @Published var alert: AlertMessage?

    private let documents: URL
    private let store: IrodoriV5ModelStore
    private let modelSource: IrodoriV5ModelSource?
    private var downloadTask: Task<Void, Never>?
    private var downloadID: UUID?
    var models: URL { activeModel?.url ?? documents.appendingPathComponent("Models") }
    private let library: IrodoriV5ReferenceLibrary
    private var engine: IrodoriV5Engine
    private let clipDirectory: URL
    private var player: AVAudioPlayer?

    init(documents: URL, support: URL, cache: URL, modelSource: IrodoriV5ModelSource? = nil) {
        self.documents = documents
        self.modelSource = modelSource
        store = IrodoriV5ModelStore(directory: support.appendingPathComponent("IrodoriVoiceLab/Downloads"))
        clipDirectory = cache.appendingPathComponent("IrodoriVoiceLab")
        library = IrodoriV5ReferenceLibrary(root: support.appendingPathComponent("IrodoriVoiceLab/References"))
        engine = IrodoriV5Engine(modelDirectory: documents.appendingPathComponent("Models"), referenceLibrary: library)
        refreshModels()
        reloadReferences()
        let selected = UserDefaults.standard.string(forKey: "trialReferenceID")
        selectedReference = references.first { $0.id.uuidString == selected }
    }

    var busy: Bool { activity != nil }

    func clearHistory() { history = SynthesisHistory() }

    private var extensionRoot: URL { documents.appendingPathComponent("DeNA", isDirectory: true) }
    @Published private(set) var accelerated = (UserDefaults.standard.object(forKey: "trialFast384") as? Bool) ?? true
    @Published private(set) var fastText = (UserDefaults.standard.object(forKey: "trialFastText") as? Bool) ?? true
    @Published private(set) var fastTextInstalled = false
    var canUseFastText: Bool { !standalone && canAccelerate && accelerated && generator == .pdd2 && fastTextInstalled }
    var standalone: Bool { activeModel?.standalone == true }
    var usingFastText: Bool { standalone || (canUseFastText && fastText) }
    @Published private(set) var standaloneBytes: UInt64?
    #if os(iOS)
    private static let defaultCompact = true
    #else
    private static let defaultCompact = false
    #endif
    @Published private(set) var compactMemory = (UserDefaults.standard.object(forKey: "trialCompactMemory") as? Bool) ?? TrialViewModel.defaultCompact
    func setCompactMemory(_ value: Bool) {
        guard !busy, usingFastText, compactMemory != value else { return }
        keepPreviousClip()
        compactMemory = value
        UserDefaults.standard.set(value, forKey: "trialCompactMemory")
        resetEngine()
    }
    @Published private(set) var hasFlexibleGraph = false
    var canAccelerate: Bool { standalone || activeModel?.format == .int8 && decoder == .w384 && hasFlexibleGraph }
    var hasExtensions: Bool { generators.count > 1 || decoders.count > 1 }
    var configurationLabel: String {
        guard let activeModel else { return "Irodori V5" }
        if standalone { return "PDD2 単体 · INT8 · w384" + (compactMemory ? " · 省メモリ" : "") }
        let name = generator == .mf ? "Small MF" : "DeNA " + generator.rawValue
        return name + " · " + activeModel.label + (decoder == .original ? "" : " · " + decoder.rawValue)
            + (usingFastText ? (compactMemory ? " · 省メモリ" : " · 最速") : (canAccelerate && accelerated ? " · 高速" : ""))
    }

    private func newEngine() -> IrodoriV5Engine {
        if standalone {
            return IrodoriV5Engine(modelDirectory: models, referenceLibrary: library,
                distillation: .standalonePDD2(at: models, compactMemory: compactMemory))
        }
        let choice = IrodoriV5Distillation(directory: extensionRoot, generator: generator,
                                            decoder: decoder, accelerated: canAccelerate && accelerated, fastText: usingFastText,
                                            compactMemory: usingFastText && compactMemory)
        let useExtension = generator != .mf || decoder != .original
        return IrodoriV5Engine(modelDirectory: models, referenceLibrary: library,
                               distillation: useExtension ? choice : nil)
    }

    private func keepPreviousClip() {
        stopPlayback()
        clearCandidate()
        if let clip = currentClip {
            if let previousClip { try? FileManager.default.removeItem(at: previousClip.url) }
            previousClip = Preview(label: configurationLabel, seed: clip.result.seed, url: clip.url)
        }
        currentClip = nil
        status = nil
    }

    func setFastText(_ value: Bool) {
        guard !busy, canUseFastText, value != fastText else { return }
        keepPreviousClip()
        fastText = value
        UserDefaults.standard.set(value, forKey: "trialFastText")
        resetEngine()
    }

    func setAccelerated(_ value: Bool) {
        guard !busy, canAccelerate, value != accelerated else { return }
        keepPreviousClip()
        accelerated = value
        UserDefaults.standard.set(value, forKey: "trialFast384")
        resetEngine()
    }

    func choose(generator newGenerator: Generator, decoder newDecoder: Decoder) {
        guard !busy, activeModel?.format == .int8, generators.contains(newGenerator), decoders.contains(newDecoder),
              generator != newGenerator || decoder != newDecoder else { return }
        keepPreviousClip()
        generator = newGenerator
        decoder = newDecoder
        hasFlexibleGraph = IrodoriV5Distillation(directory: extensionRoot, generator: newGenerator,
                                                  decoder: newDecoder).flexibleDecoder != nil
        UserDefaults.standard.set(generator.rawValue, forKey: "trialGenerator")
        UserDefaults.standard.set(decoder.rawValue, forKey: "trialDecoder")
        resetEngine()
    }

    func cancelDraft() {
        latest?.task.cancel()
        latest = nil
        renderReady = false
        draftTask?.cancel()
        draftTask = nil
        draftMS = nil
    }

    func inputChanged() {
        cancelDraft()
        guard hasSession, canAccelerate, (accelerated || standalone), !busy,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let request = try? makeRequest(text: text, style: style, seed: seed, reference: selectedReference) else { return }
        // Never render an entire document during an edit. Only the latest
        // request is retained, and nothing is played or saved until a tap.
        if autoRender && text.count <= 80 {
            draftTask = Task(priority: .userInitiated) { [weak self, engine] in
                do {
                    try await Task.sleep(for: .milliseconds(350))
                    try Task.checkCancellation()
                    let job = Task(priority: .userInitiated) { try await engine.synthesize(request) }
                    self?.latest = (request, job)
                    _ = try await job.value
                    try Task.checkCancellation()
                    self?.renderReady = true
                } catch {
                    if !Task.isCancelled { self?.latest = nil }
                }
            }
            return
        }
        let delay = usingFastText ? 90 : 180
        draftTask = Task(priority: .userInitiated) { [weak self, engine] in
            do {
                try await Task.sleep(for: .milliseconds(delay))
                try Task.checkCancellation()
                let start = ProcessInfo.processInfo.systemUptime
                try await engine.prepareInput(request)
                try Task.checkCancellation()
                self?.draftMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
            } catch {
                // Incomplete tags and partial edits are validated again on Generate.
            }
        }
    }

    private func resetEngine() {
        cancelDraft()
        hasSession = false
        lastDraftMS = nil
        lastPlaybackMS = nil
        clearHistory()
        metrics = nil
        warmed = false
        // Release the previous session and its cached plans, keeping saved audio available.
        engine = newEngine()
    }

    var canStageStandalone: Bool {
        standaloneBytes == nil && fastTextInstalled && generators.contains(.pdd2) &&
        decoders.contains(.w384) && installations.contains { $0.format == .int8 }
    }

    func stageStandalone() {
        guard !busy, canStageStandalone, let base = installations.first(where: { $0.format == .int8 })?.url else { return }
        let source = extensionRoot
        let output = documents.appendingPathComponent("Models-PDD2", isDirectory: true)
        _ = run("単体モデルを準備中…", refreshStorage: true) {
            try await Task.detached(priority: .utility) {
                try IrodoriV5Distillation.stageStandalonePDD2(base: base, extensionRoot: source, destination: output)
            }.value
            UserDefaults.standard.set("pdd2", forKey: "trialWeightFormat")
            self.storageMessage = "PDD2 単体版に切り替えました。元のモデルはそのままです。"
        }
    }

    func chooseModel(_ format: IrodoriV5ModelVariant) {
        guard !busy, installations.contains(where: { $0.format == format }) else { return }
        UserDefaults.standard.set(format.rawValue, forKey: "trialWeightFormat")
        refreshModels()
    }

    func refreshModels() {
        guard !busy else { return }
        let variants = IrodoriV5ModelVariant.allCases
        let managed = variants.compactMap { store.installed($0) }
        downloaded = Dictionary(uniqueKeysWithValues: managed.map { ($0.variant, $0) })
        partial = Dictionary(uniqueKeysWithValues: variants.map { ($0, store.partialBytes(for: $0)) })
        let manual = Installation.manual(in: documents)
        manualFormats = Set(manual.map(\.format))
        let choices = variants.compactMap { variant in
            if let copy = downloaded[variant] {
                return Installation(url: copy.directory, format: variant, downloaded: true)
            }
            return manual.first { $0.format == variant }
        }
        if choices != installations { installations = choices }
        let preferred = UserDefaults.standard.string(forKey: "trialWeightFormat")
        standaloneBytes = choices.first { $0.standalone }.map { IrodoriV5ModelBundle.installedBytes(at: $0.url) }
        let next = choices.first { $0.format.rawValue == preferred } ?? choices.first
        let onlyPDD2 = next?.standalone == true
        let availableGenerators = Generator.allCases.filter {
            IrodoriV5Distillation(directory: extensionRoot, generator: $0, decoder: .original).isInstalled
        }
        let availableDecoders = Decoder.allCases.filter {
            IrodoriV5Distillation(directory: extensionRoot, generator: .mf, decoder: $0).isInstalled
        }
        if generators != availableGenerators { generators = availableGenerators }
        if decoders != availableDecoders { decoders = availableDecoders }
        let selectedGenerator: Generator = onlyPDD2 ? .pdd2 : next?.format == .int8
            ? generators.first { $0.rawValue == UserDefaults.standard.string(forKey: "trialGenerator") } ?? .mf : .mf
        let selectedDecoder: Decoder = onlyPDD2 ? .w384 : next?.format == .int8
            ? decoders.first { $0.rawValue == UserDefaults.standard.string(forKey: "trialDecoder") } ?? .original : .original
        let graph = onlyPDD2 || IrodoriV5Distillation(directory: extensionRoot, generator: selectedGenerator,
                                           decoder: selectedDecoder).flexibleDecoder != nil
        let hasFastText = IrodoriV5Distillation.hasFastText(in: extensionRoot)
        if hasFastText != fastTextInstalled || next != activeModel || generator != selectedGenerator || decoder != selectedDecoder || graph != hasFlexibleGraph {
            keepPreviousClip()
            fastTextInstalled = hasFastText
            hasFlexibleGraph = graph
            activeModel = next
            generator = selectedGenerator
            decoder = selectedDecoder
            resetEngine()
            #if os(iOS)
            for choice in choices {
                var folder = choice.url
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? folder.setResourceValues(values)
            }
            #endif
        }
        extensionBytes = hasExtensions ? IrodoriV5ModelBundle.installedBytes(at: extensionRoot) : nil
        #if os(iOS)
        if hasExtensions {
            var root = extensionRoot
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? root.setResourceValues(values)
        }
        #endif
        ready = next != nil
        modelBytes = ready ? IrodoriV5ModelBundle.installedBytes(at: models) : nil
        refreshCapacity()
        refreshDisplay()
    }

    private func refreshCapacity() {
        let key: Set<URLResourceKey> = [.volumeAvailableCapacityKey]
        let available = (try? store.directory.resourceValues(forKeys: key).volumeAvailableCapacity)
            ?? (try? documents.resourceValues(forKeys: key).volumeAvailableCapacity)
        freeBytes = available.map { UInt64(max(0, $0)) }
    }

    func downloadModel(_ variant: IrodoriV5ModelVariant) {
        guard !busy, downloaded[variant] == nil else { return }
        downloading = variant
        downloadProgress = nil
        storageMessage = nil
        let operation = UUID()
        downloadID = operation
        downloadTask = run("\(variant.label) をダウンロード中…", refreshStorage: true) { [self] in
            defer {
                self.downloading = nil
                self.downloadID = nil
                self.downloadProgress = nil
                self.downloadTask = nil
            }
            do {
                let base = self.installations.first { $0.format == .int8 }?.url
                let target = try await self.store.install(variant, from: self.modelSource, reusing: base) { [weak self] progress in
                    Task { @MainActor in
                        guard let self, self.downloadID == operation,
                              progress.receivedBytes >= (self.downloadProgress?.receivedBytes ?? 0) else { return }
                        self.downloadProgress = progress
                    }
                }
                let selected = self.activeModel?.format ?? target.variant
                UserDefaults.standard.set(selected.rawValue, forKey: "trialWeightFormat")
                self.storageMessage = "\(variant.label) を取得しました。合成に使えます。"
            } catch is CancellationError {
                self.storageMessage = "ダウンロードを中止しました。完了済みのファイルは再開時に再利用できます。"
            } catch let error as URLError where error.code == .cancelled {
                self.storageMessage = "ダウンロードを中止しました。"
            } catch {
                self.storageMessage = error.localizedDescription
            }
        }
    }

    func cancelDownload() { downloadTask?.cancel() }

    func removeDownloaded(_ variant: IrodoriV5ModelVariant) {
        guard let copy = downloaded[variant] else { return }
        _ = run("\(variant.label) を削除中…", refreshStorage: true) {
            if self.activeModel?.url == copy.directory { await self.engine.unload() }
            try await self.store.remove(variant)
            self.storageMessage = "\(variant.label) のダウンロード版を削除しました。"
        }
    }

    func discardPartial(_ variant: IrodoriV5ModelVariant) {
        _ = run("一時ファイルを削除中…", refreshStorage: true) {
            try await self.store.discardPartial(variant)
            self.storageMessage = "\(variant.label) の一時ファイルを削除しました。"
        }
    }

    func refreshDisplay() {
        if preloadID != nil, stageStarted.duration(to: .now) >= .seconds(60) {
            stopPreload(timedOut: true)
        }
        if !busy { refreshCapacity() }
        currentBytes = IrodoriV5Memory.current()
        if player?.isPlaying == false { playing = nil }
    }

    func preload() {
        guard ready, !busy else { return }
        let request: IrodoriV5Request
        do {
            request = try makeRequest(text: text.isEmpty ? Self.defaultText : text, style: style,
                                      seed: seed, reference: selectedReference)
        } catch {
            alert = AlertMessage(text: error.localizedDescription)
            return
        }
        cancelDraft()
        stopPlayback()
        status = nil
        warmed = false
        let id = UUID()
        preloadID = id
        preloadStarted = Date()
        #if os(iOS)
        previousIdleSetting = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        #endif
        showPreloadStage(.preparing, id: id)
        let update: @Sendable (IrodoriV5PreloadStage) -> Void = { [weak self] stage in
            Task { @MainActor in self?.showPreloadStage(stage, id: id) }
        }
        preloadTask = Task(priority: .userInitiated) { [weak self, engine] in
            let result: Result<IrodoriV5Metrics, Error>
            do { result = .success(try await engine.preloadFirstSegment(request, progress: update)) }
            catch { result = .failure(error) }
            guard let self, self.preloadID == id else { return }
            self.finishPreload()
            switch result {
            case .success(let value):
                self.metrics = value
                self.measuringPreload = true
                self.warmed = true
                self.hasSession = true
                self.status = String(format: "事前ロード完了（%.1f秒）。別の文章もそのまま合成できます。", value.elapsedMS / 1000)
            case .failure(let error):
                self.alert = AlertMessage(text: error.localizedDescription)
            }
            self.refreshModels()
        }
    }

    private func showPreloadStage(_ stage: IrodoriV5PreloadStage, id: UUID) {
        guard id == preloadID else { return }
        stageStarted = .now
        switch stage {
        case .preparing: activity = "モデルを確認中"
        case .reference: activity = "参照音声を解析中"
        case .style: activity = "話し方を解析中"
        case .text: activity = "本文を解析中"
        case .generation: activity = "音声生成モデルを準備中"
        case .decoder(let index): activity = decoder != .original ? decoder.rawValue + " を準備中" : "波形復元を準備中（\(index + 1)/4）"
        }
    }

    private func finishPreload() {
        preloadID = nil
        preloadTask = nil
        preloadStarted = nil
        activity = nil
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = previousIdleSetting
        #endif
    }

    func stopPreload(timedOut: Bool = false) {
        guard preloadID != nil else { return }
        let stage = activity ?? "事前ロード"
        preloadTask?.cancel()
        finishPreload()
        // Keep the session on normal cancellation so an in-flight Core ML load
        // can be reused. Only abandon the actor when a stage stops responding.
        if timedOut {
            hasSession = false
            engine = newEngine()
        }
        status = timedOut
            ? "「\(stage)」で60秒間進まなかったため事前ロードを中止しました。空き容量を確認して再試行してください。"
            : "事前ロードを中止しました。"
    }

    func synthesize() {
        guard !busy else { return }
        let request: IrodoriV5Request
        do {
            request = try makeRequest(text: text, style: style, seed: seed, reference: selectedReference)
        } catch {
            cancelDraft()
            alert = AlertMessage(text: error.localizedDescription)
            return
        }
        let pressed = ProcessInfo.processInfo.systemUptime
        let prepared = draftMS
        let pending = latest
        latest = nil
        run("音声を合成中…") {
            let result: IrodoriV5Result
            let matched = pending?.request == request
            if matched, let pending {
                // Preserve the original synthesis time even if the samples are ready.
                result = try await pending.task.value
            } else {
                pending?.task.cancel()
                result = try await self.engine.synthesize(request)
            }
            let clip = try await self.saveClip(result, style: request.style, previous: self.currentClip?.url)
            self.currentClip = clip
            self.measuringPreload = false
            self.metrics = result.metrics
            self.play(clip.url)
            self.lastPlaybackMS = self.playing == clip.url ? (ProcessInfo.processInfo.systemUptime - pressed) * 1000 : nil
            self.usedDraft = matched
            self.lastDraftMS = prepared
            self.hasSession = true
            self.history.record(rtf: result.metrics.rtf,
                                total: (result.metrics.elapsedMS + (prepared ?? 0)) / (1000 * result.metrics.audioSeconds))
        }
    }

    func importReference(_ url: URL) {
        run("参照音声を登録中…") {
            let (item, clipped) = try await self.engine.importReference(from: url)
            self.reloadReferences()
            self.select(item)
            self.status = clipped ? "先頭30秒を参照音声として登録しました。" : "参照音声を登録しました。"
        }
    }

    func createCandidate(text: String, style: String, seed: String) {
        run("参照音声の候補を生成中…") {
            let request = try self.makeRequest(text: text, style: style, seed: seed, reference: nil)
            let result = try await self.engine.synthesize(request)
            self.candidate = try await self.saveClip(result, style: request.style, previous: self.candidate?.url)
        }
    }

    func saveAsReference(_ clip: Clip, title: String, onSaved: @escaping @MainActor () -> Void = {}) {
        run("参照音声を登録中…") {
            let limit = IrodoriV5Audio.referenceLimitSeconds * IrodoriV5Audio.sampleRate
            let samples = Array(clip.result.samples.prefix(limit))
            let item = try await self.engine.saveReference(samples: samples, title: title, origin: .generated,
                                                           seed: clip.result.seed, style: clip.style)
            self.reloadReferences()
            self.select(item)
            self.status = samples.count < clip.result.samples.count
                ? "生成した音声の先頭30秒を参照に設定しました。"
                : "生成した音声を参照に設定しました。"
            onSaved()
        }
    }

    func select(_ item: IrodoriV5Reference?) {
        selectedReference = item
        UserDefaults.standard.set(item?.id.uuidString, forKey: "trialReferenceID")
    }

    func delete(_ item: IrodoriV5Reference) {
        run("参照音声を削除中…") {
            try await self.engine.removeReference(item)
            if self.selectedReference?.id == item.id { self.select(nil) }
            self.reloadReferences()
        }
    }

    func previewReference(_ item: IrodoriV5Reference) { play(library.url(for: item)) }

    func play(_ url: URL) {
        if playing == url {
            stopPlayback()
            return
        }
        stopPlayback()
        do {
            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            #endif
            let audio = try AVAudioPlayer(contentsOf: url)
            guard audio.play() else { throw IrodoriV5Error.input("音声を再生できませんでした。") }
            player = audio
            playing = url
        } catch { alert = AlertMessage(text: error.localizedDescription) }
    }

    func stopPlayback() {
        player?.stop()
        player = nil
        playing = nil
    }

    func clearCandidate() {
        guard let candidate else { return }
        if playing == candidate.url { stopPlayback() }
        try? FileManager.default.removeItem(at: candidate.url)
        self.candidate = nil
    }

    private func reloadReferences() {
        do { references = try library.list() }
        catch { alert = AlertMessage(text: error.localizedDescription) }
    }

    private func makeRequest(text: String, style: String, seed: String, reference: IrodoriV5Reference?) throws -> IrodoriV5Request {
        guard let value = UInt32(seed.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw IrodoriV5Error.input("seed は0〜4294967295の整数で指定してください。")
        }
        return IrodoriV5Request(text: text, style: style, seed: value, referenceURL: reference.map { library.url(for: $0) })
    }

    private func saveClip(_ result: IrodoriV5Result, style: String, previous: URL?) async throws -> Clip {
        let folder = clipDirectory
        let url = try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let new = folder.appendingPathComponent("Irodori-\(result.seed)-\(UUID().uuidString.prefix(6)).wav")
            try result.writeWAV(to: new)
            return new
        }.value
        if let previous {
            if playing == previous { stopPlayback() }
            try? FileManager.default.removeItem(at: previous)
        }
        return Clip(result: result, url: url, style: style)
    }

    @discardableResult
    private func run(_ activity: String, refreshStorage: Bool = false, _ action: @escaping @MainActor () async throws -> Void) -> Task<Void, Never>? {
        guard !busy else { return nil }
        cancelDraft()
        self.activity = activity
        status = nil
        stopPlayback()
        return Task(priority: .userInitiated) {
            defer {
                self.activity = nil
                if refreshStorage { self.refreshModels() } else { self.refreshDisplay() }
            }
            do { try await action() }
            catch { self.alert = AlertMessage(text: error.localizedDescription) }
        }
    }
}
