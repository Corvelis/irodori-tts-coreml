import IrodoriTTSV5
import SwiftUI

struct ModelStorageView: View {
    private enum Removal {
        case installed(IrodoriV5ModelVariant)
        case partial(IrodoriV5ModelVariant)
    }

    @ObservedObject var model: TrialViewModel
    @State private var removal: Removal?
    @State private var confirming = false

    var body: some View {
        List {
            Section {
                LabeledContent("端末の空き容量", value: formatBytes(model.freeBytes))
                if let message = model.storageMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section("PDD2 · 推奨") {
                Text("2ステップ · INT8 · 48 kHz").font(.headline)
                Text("高速な音声合成向け。Small MF は不要です。初回の準備にはダウンロード量に加えて空き容量が必要です。")
                    .font(.footnote).foregroundStyle(.secondary)
                variantRow(.pdd2)
                if model.canStageStandalone {
                    DisclosureGroup("端末内の追加モデルを利用") {
                        Button("既存のモデルから単体版を作る") { model.stageStandalone() }
                            .disabled(model.busy)
                        Text("元のファイルは残し、共通の重みを共有します。").font(.footnote)
                    }
                }
            }
            Section("その他のモデル · Small MF") {
                ForEach([IrodoriV5ModelVariant.int8, .fp16], id: \.self) { variant in
                    DisclosureGroup("Small MF · " + variant.label + " · 4ステップ") {
                        variantRow(variant)
                    }
                }
                Text("共通ファイルは両方のモデルで利用します。削除しても表示容量の全量が空くとは限りません。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let bytes = model.extensionBytes {
                Section("DeNA · 端末内の追加モデル") {
                    LabeledContent("モデル容量（共有部分を含む）", value: formatBytes(bytes))
                    ForEach(model.generators.filter { $0 != .mf }, id: \.self) { item in
                        Label("PDD · \(item.steps)ステップ", systemImage: "checkmark.circle")
                    }
                    ForEach(model.decoders.filter { $0 != .original }, id: \.self) { item in
                        Label("\(item.rawValue) · 48 kHz", systemImage: "checkmark.circle")
                    }
                    Text("合成タブで INT8 を選ぶと切り替えられます。w768 は音質重視、w384 は速度重視です。切り替え後の初回はロード時間がかかります。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                LicenseButton()
            }
        }
        .navigationTitle("モデル")
        .confirmationDialog("モデルを削除しますか？", isPresented: $confirming,
                            titleVisibility: .visible, presenting: removal) { item in
            Button("削除", role: .destructive) {
                switch item {
                case let .installed(variant): model.removeDownloaded(variant)
                case let .partial(variant): model.discardPartial(variant)
                }
            }
        } message: { item in
            switch item {
            case let .installed(variant): Text("\(variant.label) のダウンロード版を端末から削除します。")
            case let .partial(variant): Text("\(variant.label) のダウンロード途中のファイルを削除します。")
            }
        }
        .onAppear { model.refreshModels() }
    }

    @ViewBuilder
    private func variantRow(_ variant: IrodoriV5ModelVariant) -> some View {
        #if os(iOS)
        if model.manualFormats.contains(variant) {
            Text("ファイルでの場所：このiPhone内 → Irodori V5 → \(variant.localFolder)")
                .font(.footnote).foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        #endif
        if model.downloading == variant {
            VStack(alignment: .leading, spacing: 8) {
                if let progress = model.downloadProgress {
                    let received = progress.receivedBytes - progress.localBytes
                    ProgressView(value: progress.transferBytes == 0 ? 1.0 : Double(received) / Double(progress.transferBytes)) {
                        Text(progress.receivedBytes == progress.totalBytes ? "ファイルを検証中…" : "ダウンロード中…")
                    } currentValueLabel: {
                        Text("\(formatBytes(received)) / \(formatBytes(progress.transferBytes))")
                            .monospacedDigit()
                    }
                    if progress.localBytes > 0 {
                        Text("端末内のデータを再利用 · \(formatBytes(progress.localBytes))").font(.caption)
                    }
                } else {
                    ProgressView("配布情報と端末内のデータを確認中…")
                }
                Button("一時停止") { model.cancelDownload() }.buttonStyle(.borderless)
            }
            .padding(.vertical, 4)
        } else if let copy = model.downloaded[variant] {
            LabeledContent("ダウンロード済み",
                           value: "\(formatBytes(IrodoriV5ModelBundle.installedBytes(at: copy.directory))) · \(copy.bundleVersion)")
            if model.activeModel?.format != variant {
                Button { model.chooseModel(variant) } label: { Label("このモデルを使う", systemImage: "checkmark.circle") }
                    .disabled(model.busy)
            } else {
                Label("使用中", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            Button(role: .destructive) { confirm(.installed(variant)) } label: {
                Label("ダウンロード版を削除", systemImage: "trash")
            }
            .disabled(model.busy)
        } else {
            let partial = model.partial[variant] ?? 0
            if model.manualFormats.contains(variant) {
                Label("手動配置済み", systemImage: "folder").foregroundStyle(.secondary)
                if model.activeModel?.format != variant {
                    Button("手動配置モデルを使う") { model.chooseModel(variant) }.disabled(model.busy)
                } else {
                    Label("使用中", systemImage: "checkmark.circle")
                }
            } else {
                let size = variant == .pdd2 ? "約1.46 GB" : (variant == .int8 ? "約1.57 GB" : "約2.39 GB")
                let name = variant == .pdd2 ? "PDD2" : variant.label
                Button { model.downloadModel(variant) } label: {
                    Label(partial > 0 ? "ダウンロードを再開" : "\(name) をダウンロード（\(size)）",
                          systemImage: "arrow.down.circle")
                }
                .disabled(model.busy)
                Text("Hugging Face から取得します。").font(.footnote).foregroundStyle(.secondary)
                if variant == .pdd2 && model.installations.contains(where: { $0.format == .int8 }) {
                    Text("Small MF INT8 の共通ファイルをすべて再利用できる場合、取得量は約940 MBです。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            if partial > 0 {
                Button(role: .destructive) { confirm(.partial(variant)) } label: {
                    Label("一時ファイルを削除（\(formatBytes(partial))）", systemImage: "trash")
                }
                .disabled(model.busy)
            }
        }
    }

    private func confirm(_ item: Removal) {
        removal = item
        confirming = true
    }

    private func formatBytes(_ value: UInt64?) -> String {
        guard let value else { return "計測中" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }
}
