import IrodoriTTSV5
import Combine
import SwiftUI
import UniformTypeIdentifiers

private let indigo = Color(red: 0.29, green: 0.26, blue: 0.66)
private let lightIndigo = Color(red: 0.69, green: 0.69, blue: 1.0)
#if os(macOS)
private let canvas = Color(nsColor: .windowBackgroundColor)
private let panel = Color.primary.opacity(0.055)
private let editor = Color(nsColor: .textBackgroundColor)
#else
private let canvas = Color(uiColor: .systemGroupedBackground)
private let panel = Color(uiColor: .secondarySystemGroupedBackground)
private let editor = Color(uiColor: .tertiarySystemFill)
#endif

struct TrialView: View {
    private enum Page { case synthesis, models, references }

    @StateObject var model: TrialViewModel
    @State private var page = Page.synthesis
    @State private var importing = false
    @State private var building = false
    @State private var pendingDeletion: IrodoriV5Reference?
    @State private var showingDeletion = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(model: TrialViewModel) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        TabView(selection: $page) {
            NavigationStack { synthesis }
                .tabItem { Label("合成", systemImage: "waveform") }
                .tag(Page.synthesis)
            NavigationStack { ModelStorageView(model: model) }
                .tabItem { Label("モデル", systemImage: "internaldrive") }
                .tag(Page.models)
            NavigationStack { references }
                .tabItem { Label("参照音声", systemImage: "person.crop.circle") }
                .tag(Page.references)
        }
        .tint(colorScheme == .dark ? lightIndigo : indigo)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: false) { result in
            switch result {
            case let .success(urls):
                if let url = urls.first { model.importReference(url) }
            case let .failure(error):
                if (error as NSError).code != NSUserCancelledError {
                    model.alert = .init(text: error.localizedDescription)
                }
            }
        }
        .sheet(isPresented: $building, onDismiss: model.clearCandidate) {
            ReferenceBuilder(model: model, initialStyle: model.style, initialSeed: model.seed)
        }
        .alert(item: Binding(get: { building ? nil : model.alert }, set: { model.alert = $0 })) { message in
            trialAlert(message)
        }
        .confirmationDialog("参照音声を削除しますか？", isPresented: $showingDeletion, titleVisibility: .visible,
                            presenting: pendingDeletion) { item in
            Button("削除", role: .destructive) { model.delete(item) }
        } message: { item in
            Text(item.title)
        }
        .onReceive(ticker) { _ in
            if model.ready { model.refreshDisplay() } else { model.refreshModels() }
        }
        .onChange(of: model.text) { _, _ in model.inputChanged() }
        .onChange(of: model.seed) { _, _ in
            if model.autoRender { model.inputChanged() }
        }
        .onChange(of: model.style) { _, _ in model.inputChanged() }
        .onChange(of: model.selectedReference?.id) { _, _ in model.inputChanged() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.refreshModels() } else { model.cancelDraft() }
        }
    }

    private var synthesis: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                if !model.ready {
                    Button { page = .models } label: { Label("モデルを取得", systemImage: "arrow.down.circle") }
                        .buttonStyle(.borderedProminent)
                }
                if model.installations.count > 1, let selected = model.activeModel {
                    Picker("モデル", selection: Binding(get: { selected.format }, set: model.chooseModel)) {
                        ForEach(model.installations, id: \.format) { item in
                            Text(item.label).tag(item.format)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(model.busy)
                    .accessibilityHint("切り替えると事前ロードと計測結果がリセットされます。直前の音声は再生できます。")
                }
                if model.standalone || (model.activeModel?.format == .int8 && model.hasExtensions) {
                    DisclosureGroup("詳細設定") { comparisonControls }
                }
                section {
                    TrialTagEditor(title: "読み上げる文章", text: $model.text, background: editor)
                    TextField("話し方の指定（任意）", text: $model.style, axis: .vertical)
                        .lineLimit(1...3)
                        .textFieldStyle(.roundedBorder)
                    Text("例：落ち着いた声で、少しゆっくり話す")
                        .font(.footnote).foregroundStyle(.secondary)
                    SeedField(seed: $model.seed)
                    Picker("参照音声", selection: Binding(get: { model.selectedReference?.id }, set: { id in
                        model.select(model.references.first { $0.id == id })
                    })) {
                        Text("なし").tag(UUID?.none)
                        ForEach(model.references) { item in Text(item.title).tag(Optional(item.id)) }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if model.selectedReference != nil {
                        Text("他の人の声を再現するには、本人の明示的な同意が必要です。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .disabled(model.busy)
                HStack(spacing: 10) {
                    Button(action: model.preload) {
                        Label("事前ロード", systemImage: "bolt.circle")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button(action: model.synthesize) {
                        Label(model.renderReady ? "再生する" : "合成", systemImage: model.renderReady ? "play.fill" : "waveform")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(indigo)
                }
                .controlSize(.large)
                .disabled(!model.ready || model.busy)
                statusLine
                if let clip = model.currentClip {
                    AudioActions(clip: clip, model: model, useTitle: "この音声を参照に登録") {
                        model.saveAsReference(clip, title: "合成音声 · seed \(clip.result.seed)")
                    }
                }
                if let previous = model.previousClip {
                    Button { model.play(previous.url) } label: {
                        Label(model.playing == previous.url ? "停止" : "前の音声を再生 · \(previous.label) · seed \(previous.seed)",
                              systemImage: model.playing == previous.url ? "stop.circle" : "play.circle")
                    }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                    .disabled(model.busy)
                }
                if let metrics = model.metrics {
                    MetricsCard(metrics: metrics, steps: model.generator.steps, preload: model.measuringPreload,
                                playbackMS: model.lastPlaybackMS, draftMS: model.lastDraftMS, usedDraft: model.usedDraft)
                }
                if let synthesis = model.history.synthesis, let total = model.history.includingLoad {
                    section {
                        HStack {
                            Text("直近\(synthesis.count)回の合成").font(.headline)
                            Spacer()
                            Button("集計をリセット", action: model.clearHistory)
                                .font(.footnote).disabled(model.busy)
                        }
                        Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                            GridRow {
                                Text("RTF").gridColumnAlignment(.leading)
                                Text("0.02以下")
                                Text("中央値")
                                Text("P95")
                            }.foregroundStyle(.secondary)
                            historyRow("合成", synthesis)
                            historyRow("準備込", total)
                        }
                        .font(.footnote.monospacedDigit())
                        Text("準備込は本文の先読み・追加ロードを含みます。直近50回まで。事前ロード・参照候補の作成・保存・再生は除きます。P95は遅い側の目安で、20回未満では最大値です。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 16)
            #if os(macOS)
            .padding(.top, 12)
            .frame(maxWidth: 740)
            #endif
            .padding(.bottom, 24)
        }
        #if os(iOS)
        .scrollDismissesKeyboard(.interactively)
        #endif
        .background(canvas)
        .navigationTitle("Irodori V5")
    }

    private var comparisonControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.standalone {
                Text("音声生成 · MF / DeNA PDD（ステップ数）").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Picker("音声生成", selection: Binding(get: { model.generator }, set: {
                    model.choose(generator: $0, decoder: model.decoder)
                })) {
                    ForEach(model.generators, id: \.self) { item in
                        Text(item == .mf ? "MF 4" : "PDD \(item.steps)").tag(item)
                    }
                }
                Text("デコーダー · 48 kHz").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Picker("デコーダー", selection: Binding(get: { model.decoder }, set: {
                    model.choose(generator: model.generator, decoder: $0)
                })) {
                    ForEach(model.decoders, id: \.self) { item in
                        Text(item == .original ? "標準" : item.rawValue).tag(item)
                    }
                }
                if model.canAccelerate {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("高速モード").font(.subheadline.weight(.medium))
                            Text("事前ロードは初めに1回。入力が止まると本文を先読みします。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Toggle("高速モード", isOn: Binding(get: { model.accelerated }, set: { model.setAccelerated($0) }))
                            .toggleStyle(.switch)
                    }
                    if model.canUseFastText {
                        Toggle(isOn: Binding(get: { model.fastText }, set: { model.setFastText($0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("最速モード（実験版）").font(.subheadline.weight(.medium))
                                Text("本文もANEで処理します。メモリ使用量が増え、読み方や声に差が出ることがあります。")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                    }
                }
            }
            if model.usingFastText {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("省メモリ").font(.subheadline.weight(.medium))
                        Text("常駐モデルを減らします。短い文では合成に少し時間がかかる場合があります。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("省メモリ", isOn: Binding(get: { model.compactMemory }, set: model.setCompactMemory))
                        .toggleStyle(.switch)
                }
            }
            if model.standalone || (model.canAccelerate && model.accelerated) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("先行合成").font(.subheadline.weight(.medium))
                        Text("80文字まで。入力が0.35秒止まると合成し、タップで再生します。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("先行合成", isOn: Binding(get: { model.autoRender }, set: { model.setAutoRender($0) }))
                        .toggleStyle(.switch)
                }
            }
        }
        .labelsHidden()
        .pickerStyle(.segmented)
        .disabled(model.busy)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.configurationLabel).font(.headline)
                Text(model.ready ? (model.warmed ? "モデルを事前ロード済み" : "端末内モデルを利用できます") : "モデル未配置")
                    .font(.footnote).foregroundStyle(.secondary)
                if let bytes = model.modelBytes {
                    Text("\(model.standalone ? "単体モデル" : "基本モデル") \(memoryLabel(bytes))  ·  空き \(memoryLabel(model.freeBytes))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 5) {
                Text("現在のRAM").font(.caption).foregroundStyle(.secondary)
                Text(memoryLabel(model.currentBytes)).font(.subheadline.monospacedDigit().weight(.semibold))
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var statusLine: some View {
        if let started = model.preloadStarted, let activity = model.activity {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(activity)
                    Text(started, style: .timer).monospacedDigit().fixedSize()
                    Spacer(minLength: 0)
                    Button("中止") { model.stopPreload() }.buttonStyle(.bordered)
                }
                Text(model.standalone || (model.canAccelerate && model.accelerated)
                     ? "短文から長文までまとめて準備します。初回は数十秒かかることがあります。"
                     : "最初の区間を使って準備します。初回は数十秒かかることがあります。")
                    .font(.caption).foregroundStyle(.secondary)
            }.font(.subheadline)
        } else if let activity = model.activity {
            HStack(spacing: 10) { ProgressView(); Text(activity) }.font(.subheadline)
                .accessibilityElement(children: .combine)
        } else if let status = model.status {
            Text(status).font(.footnote).foregroundStyle(.secondary)
        } else if !model.ready {
            Text("「モデル」タブから PDD2 をダウンロードすると合成できます。")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private var references: some View {
        List {
            Section {
                Button { importing = true } label: { Label("ファイルから追加", systemImage: "folder.badge.plus") }
                Button { building = true } label: { Label("seedと指示から作る", systemImage: "waveform.badge.plus") }
            } footer: {
                Text("WAV、M4A、MP3 などを登録できます。30秒を超える音声は先頭30秒を使います。")
            }
            .disabled(!model.ready || model.busy)
            Section {
                Text("利用許可のある録音を使ってください。他の人の声を再現するには、本人の明示的な同意が必要です。")
                    .font(.subheadline)
                Text("無断のなりすましや、人を欺いたり誤情報を広めたりするための利用は禁止です。")
                    .font(.subheadline)
                LicenseButton()
            }
            Section("登録済み") {
                Button { model.select(nil) } label: {
                    HStack {
                        Text("参照音声なし").foregroundStyle(.primary)
                        Spacer()
                        if model.selectedReference == nil { Image(systemName: "checkmark").foregroundStyle(.tint) }
                    }
                }
                ForEach(model.references) { item in
                    HStack(spacing: 12) {
                        Button { model.select(item) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).foregroundStyle(.primary)
                                Text(referenceDetails(item)).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        if model.selectedReference?.id == item.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        Button { model.previewReference(item) } label: {
                            Image(systemName: "play.circle").font(.title2)
                        }
                        .accessibilityLabel("参照音声を試聴")
                        #if os(macOS)
                        Button(role: .destructive) {
                            pendingDeletion = item
                            showingDeletion = true
                        } label: { Image(systemName: "trash") }
                        .accessibilityLabel("参照音声を削除")
                        #endif
                    }
                    .buttonStyle(.borderless)
                    .swipeActions {
                        Button(role: .destructive) {
                            pendingDeletion = item
                            showingDeletion = true
                        } label: { Label("削除", systemImage: "trash") }
                    }
                }
            }
            .disabled(model.busy)
            if model.activity != nil || model.status != nil { statusLine }
        }
        .navigationTitle("参照音声")
    }

    private func referenceDetails(_ item: IrodoriV5Reference) -> String {
        let seconds = String(format: "%.1f秒", item.seconds)
        return item.seed.map { "\(seconds) · seed \($0)" } ?? seconds
    }
}

@MainActor
private struct ReferenceBuilder: View {
    @ObservedObject var model: TrialViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var text = TrialViewModel.defaultReference
    @State private var style: String
    @State private var seed: String
    @State private var title = "生成した参照音声"

    init(model: TrialViewModel, initialStyle: String, initialSeed: String) {
        self.model = model
        _style = State(initialValue: initialStyle)
        _seed = State(initialValue: initialSeed)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TrialTagEditor(title: "参照で読む文章", text: $text, background: editor)
                    TextField("参照の話し方（任意）", text: $style, axis: .vertical).lineLimit(1...3)
                    SeedField(seed: $seed)
                } footer: {
                    Text("参照なしで候補を生成します。話し方の指示とseedを変えながら試聴できます。")
                }
                .disabled(model.busy)
                Button { model.createCandidate(text: text, style: style, seed: seed) } label: {
                    Label("候補を生成", systemImage: "waveform")
                }
                .disabled(model.busy)
                if let activity = model.activity { HStack { ProgressView(); Text(activity) } }
                if let clip = model.candidate {
                    Section("試聴と保存") {
                        TextField("参照音声の名前", text: $title)
                        AudioActions(clip: clip, model: model, useTitle: "この参照音声を使う") {
                            model.saveAsReference(clip, title: title) { dismiss() }
                        }
                    }
                    MetricsCard(metrics: clip.result.metrics, steps: model.generator.steps)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("参照音声を作る")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("閉じる") { dismiss() }.disabled(model.busy) } }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 560)
        #endif
        .interactiveDismissDisabled(model.busy)
        .alert(item: $model.alert, content: trialAlert)
        .onChange(of: text) { _, _ in model.clearCandidate() }
        .onChange(of: style) { _, _ in model.clearCandidate() }
        .onChange(of: seed) { _, _ in model.clearCandidate() }
    }
}

private struct SeedField: View {
    @Binding var seed: String

    var body: some View {
        HStack {
            Text("seed").font(.subheadline.weight(.semibold))
            TextField("0〜4294967295", text: $seed)
                .textFieldStyle(.roundedBorder)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .monospacedDigit()
                .accessibilityLabel("seed")
            Button { seed = String(UInt32.random(in: 0...UInt32.max)) } label: { Image(systemName: "dice") }
                .buttonStyle(.borderless).accessibilityLabel("ランダムなseedに変更")
        }
    }
}

@MainActor
private struct AudioActions: View {
    let clip: TrialViewModel.Clip
    @ObservedObject var model: TrialViewModel
    let useTitle: String
    let use: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                Button { model.play(clip.url) } label: {
                    Label(model.playing == clip.url ? "停止" : "再生", systemImage: model.playing == clip.url ? "stop.fill" : "play.fill")
                }
                ShareLink(item: clip.url) { Label("WAV", systemImage: "square.and.arrow.up") }
                Spacer()
                Text("seed \(clip.result.seed)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            Button(action: use) { Label(useTitle, systemImage: "plus.circle") }.font(.subheadline)
        }
        .buttonStyle(.borderless)
        .disabled(model.busy)
    }
}

private func historyRow(_ title: String, _ summary: SynthesisHistory.Summary) -> some View {
    GridRow {
        Text(title)
        Text("\(summary.belowTarget)/\(summary.count)")
        Text(String(format: "%.4f", summary.median))
        Text(String(format: "%.4f", summary.p95))
    }
}

private struct MetricsCard: View {
    let metrics: IrodoriV5Metrics
    let steps: Int
    var preload = false
    var playbackMS: Double? = nil
    var draftMS: Double? = nil
    var usedDraft = false
    private var combinedMS: Double { metrics.elapsedMS + (preload ? 0 : (draftMS ?? 0)) }
    private var combinedRTF: Double { combinedMS / (1000 * metrics.audioSeconds) }
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        section {
            HStack(alignment: .top, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(preload ? "事前ロード時の合成 RTF" : "合成 RTF").font(.caption.weight(.semibold))
                    Text(metrics.rtf, format: .number.precision(.fractionLength(4)))
                        .font(.system(.title, design: .rounded, weight: .heavy)).monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("計測中ピーク RAM").font(.caption.weight(.semibold))
                    Text(memoryLabel(metrics.memory.peakBytes)).font(.title2.weight(.bold)).monospacedDigit()
                }
            }
            .foregroundStyle(colorScheme == .dark ? lightIndigo : indigo)
            Text(String(format: "合成 %.0f ms  ·  音声 %.2f 秒", metrics.synthesisMS, metrics.audioSeconds))
                .font(.subheadline.monospacedDigit())
            if !preload, let playbackMS {
                if usedDraft {
                    Text("先行合成の処理時間を使ってRTFを計算しています。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text(String(format: "タップから再生要求まで %.0f ms", playbackMS))
                    .font(.subheadline.weight(.semibold)).monospacedDigit()
            }
            Text("合成前 \(memoryLabel(metrics.memory.startBytes))  ·  完了時 \(memoryLabel(metrics.memory.endBytes))")
                .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("処理の内訳") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(preload ? "ロード込み RTF" : "準備・ロード込み RTF")
                        Spacer()
                        Text(combinedRTF, format: .number.precision(.fractionLength(4))).monospacedDigit()
                    }
                    .fontWeight(.semibold)
                    metric("合計処理時間", combinedMS)
                    if !preload, let draftMS {
                        metric("入力中の準備", draftMS)
                        metric("ロード込みの処理時間", metrics.elapsedMS)
                        HStack {
                            Text("ロード込み RTF")
                            Spacer()
                            Text(metrics.totalRTF, format: .number.precision(.fractionLength(4))).monospacedDigit()
                        }
                    }
                    metric("追加のモデルロード", metrics.loadMS)
                    Divider()
                    metric("参照音声の準備", metrics.referenceMS)
                    metric("本文・話し方", metrics.textMS + metrics.styleMS)
                    metric("発話長の予測", metrics.durationMS)
                    metric("DiT \(steps)ステップ", metrics.ditMS)
                    if let units = metrics.ditComputeUnits {
                        Text("DiT の実行設定　\(units)").font(.footnote).foregroundStyle(.secondary)
                    }
                    metric(metrics.flexibleDecoderUsed == true ? "音声デコード · GPU" : "音声デコード", metrics.decoderMS)
                    Text("\(metrics.segments) 区間  ·  最長 \(metrics.longestTextTokens) トークン")
                        .monospacedDigit()
                    Text("RAMはアプリプロセスの計測値。ピークは20 ms間隔で記録。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.top, 8)
            }
            .font(.subheadline)
        }
    }

    private func metric(_ name: String, _ value: Double) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(String(format: "%.0f ms", value)).monospacedDigit()
        }
    }
}

private func trialAlert(_ message: TrialViewModel.AlertMessage) -> Alert {
    Alert(title: Text("Irodori"), message: Text(message.text), dismissButton: .default(Text("閉じる")))
}

private func section(@ViewBuilder content: () -> some View) -> some View {
    VStack(alignment: .leading, spacing: 12, content: content)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panel, in: RoundedRectangle(cornerRadius: 17))
}

private func memoryLabel(_ bytes: UInt64?) -> String {
    guard let bytes else { return "―" }
    let mib = Double(bytes) / 1_048_576
    return mib >= 1024 ? String(format: "%.2f GiB", mib / 1024) : String(format: "%.0f MiB", mib)
}
