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
        let format: IrodoriV5ModelKind
        let downloaded: Bool

        var standalone: Bool { format == .pdd2 }
        var label: String { standalone ? "PDD2" : "MF " + format.label }

        static func manual(in directory: URL) -> [Installation] {
            IrodoriV5ModelKind.allCases.compactMap { expected in
                let url = directory.appendingPathComponent(expected.localFolder, isDirectory: true)
                guard let format = try? IrodoriV5ModelBundle.kind(at: url),
                      format == expected || (expected == .mfFP16 && format == .mfInt8) else { return nil }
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
    var generator: IrodoriV5Distillation.Generator { standalone ? .pdd2 : .mf }
    enum Decoder: String {
        case original, ane
        var sdk: IrodoriV5Decoder {
            switch self {
            case .original: return .standard
            case .ane: return .fastANE
            }
        }
        var label: String { self == .ane ? "Fast Decoder" : "48 kHz" }
    }
    @Published private(set) var installedDecoders: Set<Decoder> = [.original]
    @Published private(set) var decoderPartials: [Decoder: UInt64] = [:]
    @Published private(set) var downloadingDecoder: Decoder?
    private func refreshDecoders() {
        installedDecoders = store.installedDecoder(.fastANE) == nil ? [.original] : [.original, .ane]
        decoderPartials[.ane] = store.partialDecoderBytes(.fastANE)
        if !installedDecoders.contains(decoderChoice) { selectDecoder(.original) }
    }
    @Published private(set) var decoderChoice = UserDefaults.standard.string(forKey: "trialDecoder").flatMap(Decoder.init(rawValue:))
        ?? .original
    var fastDecoder: Bool { decoderChoice != .original }
    private var preloadedDecoders = Set<Decoder>()

    func selectDecoder(_ choice: Decoder) {
        guard !busy, installedDecoders.contains(choice), decoderChoice != choice else { return }
        cancelDraft()
        keepPreviousClip()
        decoderChoice = choice
        UserDefaults.standard.set(choice.rawValue, forKey: "trialDecoder")
        metrics = nil
        lastPlaybackMS = nil
        lastDraftMS = nil
        measuringPreload = false
        warmed = preloadedDecoders.contains(choice)
        clearHistory()
    }
    @Published private(set) var warmed = false
    @Published private(set) var preloadStarted: Date?
    private var draftTask: Task<Void, Never>?
    private var draftMS: Double?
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
    @Published private(set) var capacity: IrodoriV5ModelStore.StorageCapacity?
    private var capacityTask: Task<Void, Never>?
    @Published private(set) var downloaded = [IrodoriV5ModelKind: IrodoriV5InstalledPack]()
    @Published private(set) var partial = [IrodoriV5ModelKind: UInt64]()
    @Published private(set) var manualFormats = Set<IrodoriV5ModelKind>()
    @Published private(set) var downloading: IrodoriV5ModelKind?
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

    var standalone: Bool { activeModel?.standalone == true }

    // Remember the last installed MF precision independently of PDD2.
    var preferredMF: IrodoriV5ModelKind? {
        let saved = UserDefaults.standard.string(forKey: "trialMFPrecision")
        let mf = installations.filter { !$0.standalone }
        return (mf.first { $0.format.rawValue == saved } ?? mf.first)?.format
    }

    func isInstalled(_ format: IrodoriV5ModelKind) -> Bool {
        installations.contains { $0.format == format }
    }

    #if os(iOS)
    private static let defaultCompact = true
    #else
    private static let defaultCompact = false
    #endif
    @Published private(set) var compactMemory = (UserDefaults.standard.object(forKey: "trialCompactMemory") as? Bool) ?? TrialViewModel.defaultCompact
    func setCompactMemory(_ value: Bool) {
        guard !busy, standalone, compactMemory != value else { return }
        keepPreviousClip()
        compactMemory = value
        UserDefaults.standard.set(value, forKey: "trialCompactMemory")
        resetEngine()
    }
    var configurationLabel: String {
        guard let activeModel else { return "Irodori V5" }
        if standalone { return "PDD2 · 2ステップ" + (compactMemory ? " · 省メモリ" : "") }
        return "MF · " + activeModel.format.label + " · 4ステップ"
    }

    private func newEngine() -> IrodoriV5Engine {
        // Decoder selection is per request so both settings share the generator session.
        if standalone {
            return IrodoriV5Engine(modelDirectory: models, referenceLibrary: library,
                distillation: .standalonePDD2(at: models, compactMemory: compactMemory), decoderStore: store)
        }
        return IrodoriV5Engine(modelDirectory: models, referenceLibrary: library, decoderStore: store)
    }

    private func keepPreviousClip() {
        stopPlayback()
        clearCandidate()
        if let clip = currentClip {
            if let previousClip { try? FileManager.default.removeItem(at: previousClip.url) }
            previousClip = Preview(label: (activeModel?.label ?? "V5") + (clip.result.sampleRate == 24000 ? " · Fast Decoder" : " · 48 kHz"), seed: clip.result.seed, url: clip.url)
        }
        currentClip = nil
        status = nil
    }

    func cancelDraft() {
        draftTask?.cancel()
        draftTask = nil
        draftMS = nil
    }

    func inputChanged() {
        cancelDraft()
        guard hasSession, standalone, !busy,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard let request = try? makeRequest(text: text, style: style, seed: seed, reference: selectedReference) else { return }
        // Only prepare text and voice conditions. Generate audio on explicit request.
        draftTask = Task(priority: .userInitiated) { [weak self, engine] in
            do {
                try await Task.sleep(for: .milliseconds(90))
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
        preloadedDecoders.removeAll()
        lastDraftMS = nil
        lastPlaybackMS = nil
        clearHistory()
        metrics = nil
        warmed = false
        // Release the previous session and its cached plans, keeping saved audio available.
        engine = newEngine()
    }

    func chooseModel(_ format: IrodoriV5ModelKind) {
        guard !busy, isInstalled(format), activeModel?.format != format else { return }
        UserDefaults.standard.set(format.rawValue, forKey: "trialWeightFormat")
        refreshModels()
    }

    func refreshModels() {
        guard !busy else { return }
        refreshDecoders()
        let variants: [IrodoriV5ModelKind] = [.mfInt8, .mfFP16, .pdd2]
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
        let next = choices.first { $0.format.rawValue == preferred } ?? choices.first
        if next != activeModel {
            keepPreviousClip()
            activeModel = next
            if let next {
                UserDefaults.standard.set(next.format.rawValue, forKey: "trialWeightFormat")
                if !next.standalone {
                    UserDefaults.standard.set(next.format.rawValue, forKey: "trialMFPrecision")
                }
            }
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
        ready = next != nil
        modelBytes = ready ? IrodoriV5ModelBundle.installedBytes(at: models) : nil
        refreshCapacity()
        refreshDisplay()
    }

    private func refreshCapacity() {
        let destination = store.directory
        let fallback = documents
        capacityTask?.cancel()
        capacityTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let snapshot = await Task.detached(priority: .utility) {
                // Downloads may not exist yet. Ask the closest existing parent.
                var url = destination
                while !FileManager.default.fileExists(atPath: url.path) {
                    let parent = url.deletingLastPathComponent()
                    if parent.path == url.path { break }
                    url = parent
                }
                let result = IrodoriV5ModelStore.storageCapacity(at: url)
                if result.downloadBytesAvailable != nil { return result }
                return IrodoriV5ModelStore.storageCapacity(at: fallback)
            }.value
            guard !Task.isCancelled else { return }
            self?.capacity = snapshot
        }
    }

    func downloadModel(_ variant: IrodoriV5ModelKind) {
        guard !busy, downloaded[variant] == nil else { return }
        downloading = variant
        beginDownload(variant.label) { [self] progress in
            let base = installations.first { $0.format == .mfInt8 }?.url
            let target = try await store.install(variant, from: modelSource, reusing: base, progress: progress)
            let selected = activeModel?.format ?? target.variant
            UserDefaults.standard.set(selected.rawValue, forKey: "trialWeightFormat")
        }
    }

    func downloadDecoder(_ choice: Decoder) {
        guard !busy, !installedDecoders.contains(choice) else { return }
        downloadingDecoder = choice
        beginDownload(choice.label) { [self] progress in
            try await store.installDecoder(choice.sdk, from: modelSource ?? .fastDecoder, progress: progress)
        }
    }

    func removeDecoder(_ choice: Decoder) {
        guard !busy, choice != .original else { return }
        if decoderChoice == choice { selectDecoder(.original) }
        _ = run("\(choice.label) を削除中…", refreshStorage: true) { [self] in
            if installedDecoders.contains(choice) {
                await engine.unload()
                resetEngine()
            }
            try await store.removeDecoder(choice.sdk)
            storageMessage = "\(choice.label) を削除しました。"
        }
    }

    private func beginDownload(_ label: String,
        action: @escaping @MainActor (@escaping @Sendable (IrodoriV5DownloadProgress) -> Void) async throws -> Void) {
        downloadProgress = nil
        storageMessage = nil
        let operation = UUID()
        downloadID = operation
        downloadTask = run("\(label) をダウンロード中…", refreshStorage: true) { [self] in
            defer {
                self.downloadingDecoder = nil
                self.downloading = nil
                self.downloadID = nil
                self.downloadProgress = nil
                self.downloadTask = nil
            }
            do {
                try await action { [weak self] progress in
                    Task { @MainActor in
                        guard let self, self.downloadID == operation,
                              progress.receivedBytes >= (self.downloadProgress?.receivedBytes ?? 0) else { return }
                        self.downloadProgress = progress
                    }
                }
                self.storageMessage = "\(label) を取得しました。"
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

    func removeDownloaded(_ variant: IrodoriV5ModelKind) {
        guard let copy = downloaded[variant] else { return }
        _ = run("\(variant.label) を削除中…", refreshStorage: true) {
            if self.activeModel?.url == copy.directory { await self.engine.unload() }
            try await self.store.remove(variant)
            self.storageMessage = "\(variant.label) のダウンロード版を削除しました。"
        }
    }

    func discardPartial(_ variant: IrodoriV5ModelKind) {
        _ = run("一時ファイルを削除中…", refreshStorage: true) {
            try await self.store.discardPartial(variant)
            self.storageMessage = "\(variant.label) の一時ファイルを削除しました。"
        }
    }

    func refreshDisplay() {
        if preloadID != nil, stageStarted.duration(to: .now) >= .seconds(60) {
            stopPreload(timedOut: true)
        }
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
                self.preloadedDecoders.insert(self.decoderChoice)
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
        case .decoder: activity = "波形復元を準備中"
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
            preloadedDecoders.removeAll()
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
        run("音声を合成中…") {
            let result = try await self.engine.synthesize(request)
            let clip = try await self.saveClip(result, style: request.style, previous: self.currentClip?.url)
            self.currentClip = clip
            self.measuringPreload = false
            self.metrics = result.metrics
            self.play(clip.url)
            self.lastPlaybackMS = self.playing == clip.url ? (ProcessInfo.processInfo.systemUptime - pressed) * 1000 : nil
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
            let limit = IrodoriV5Audio.referenceLimitSeconds * clip.result.sampleRate
            let item: IrodoriV5Reference
            if clip.result.sampleRate == IrodoriV5Audio.sampleRate {
                item = try await self.engine.saveReference(samples: Array(clip.result.samples.prefix(limit)),
                    title: title, origin: .generated, seed: clip.result.seed, style: clip.style)
            } else {
                item = try await self.engine.saveGeneratedReference(from: clip.url, title: title,
                    seed: clip.result.seed, style: clip.style)
            }
            self.reloadReferences()
            self.select(item)
            self.status = limit < clip.result.samples.count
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
        var request = IrodoriV5Request(text: text, style: style, seed: value, referenceURL: reference.map { library.url(for: $0) })
        request.decoder = decoderChoice.sdk
        return request
    }

    private func saveClip(_ result: IrodoriV5Result, style: String, previous: URL?) async throws -> Clip {
        let folder = clipDirectory
        let url = try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let new = folder.appendingPathComponent("Irodori-\(result.sampleRate / 1000)k-\(result.seed)-\(UUID().uuidString.prefix(6)).wav")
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
