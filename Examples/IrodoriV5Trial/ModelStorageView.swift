import IrodoriTTSV5
import SwiftUI

struct ModelStorageView: View {
    private enum Removal {
        case installed(IrodoriV5ModelKind)
        case partial(IrodoriV5ModelKind)
        case decoder(TrialViewModel.Decoder)
    }

    @ObservedObject var model: TrialViewModel
    @State private var removal: Removal?
    @State private var confirming = false

    var body: some View {
        List {
            Section {
                if let capacity = model.capacity {
                    LabeledContent("モデル保存に使える目安", value: formatBytes(capacity.downloadBytesAvailable))
                    if capacity.importantUsageBytes != nil, let free = capacity.availableBytes {
                        LabeledContent("現在の空き容量", value: formatBytes(free))
                            .font(.subheadline).foregroundStyle(.secondary)
                        Text("保存時にシステムが確保できる容量を含むため、現在の空きや「設定」の表示とは異なる場合があります。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    LabeledContent("モデル保存に使える目安", value: "計測中")
                }
                if let message = model.storageMessage {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section("MF · INT8 · 4ステップ") {
                variantRow(.mfInt8)
            }
            Section("MF · FP16 · 4ステップ") {
                variantRow(.mfFP16)
            }
            Section("PDD2 · 2ステップ") {
                variantRow(.pdd2)
            }
            Section("Fast Decoder · 24 kHz（任意）") {
                Text("MF と PDD2 で共用します。48 kHz のまま使う場合は追加不要です。")
                    .font(.footnote).foregroundStyle(.secondary)
                decoderRow(.ane)
            }
            Section {
                Text("初回の準備には追加の空き容量が必要です。モデル間で共有するファイルは、片方を削除しても残ります。")
                    .font(.footnote).foregroundStyle(.secondary)
                LicenseButton()
            }
        }
        .navigationTitle("モデル")
        .confirmationDialog("モデルを削除しますか？", isPresented: $confirming,
                            titleVisibility: .visible, presenting: removal) { item in
            Button("削除", role: .destructive) {
                switch item {
                case let .decoder(choice): model.removeDecoder(choice)
                case let .installed(variant): model.removeDownloaded(variant)
                case let .partial(variant): model.discardPartial(variant)
                }
            }
        } message: { item in
            switch item {
            case let .decoder(choice): Text("\(choice.label) のファイルを削除します。MF、PDD2、参照音声は残ります。")
            case let .installed(variant): Text("\(variant.label) のダウンロード版を端末から削除します。")
            case let .partial(variant): Text("\(variant.label) のダウンロード途中のファイルを削除します。")
            }
        }
        .onAppear { model.refreshModels() }
    }

    @ViewBuilder
    private func variantRow(_ variant: IrodoriV5ModelKind) -> some View {
        #if os(iOS)
        if model.manualFormats.contains(variant) {
            Text("ファイルでの場所：このiPhone内 → Irodori V5 → \(variant.localFolder)")
                .font(.footnote).foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        #endif
        if model.downloading == variant {
            progressRow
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
                let size = variant == .pdd2 ? "約1.46 GB" : (variant == .mfInt8 ? "約1.57 GB" : "約2.39 GB")
                let name = variant == .pdd2 ? "PDD2" : variant.label
                Button { model.downloadModel(variant) } label: {
                    Label(partial > 0 ? "ダウンロードを再開" : "\(name) をダウンロード（\(size)）",
                          systemImage: "arrow.down.circle")
                }
                .disabled(model.busy)
                Text("Hugging Face から取得します。").font(.footnote).foregroundStyle(.secondary)
                if variant == .pdd2 && model.installations.contains(where: { $0.format == .mfInt8 }) {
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

    @ViewBuilder
    private func decoderRow(_ choice: TrialViewModel.Decoder) -> some View {
        let installed = model.installedDecoders.contains(choice)
        let partial = model.decoderPartials[choice]
        LabeledContent("ANE · FP16",
                       value: formatBytes(choice.sdk.downloadBytes))
        if model.downloadingDecoder == choice {
            progressRow
        } else if installed {
            if model.decoderChoice != choice {
                Button("\(choice.label) を使う") { model.selectDecoder(choice) }.disabled(model.busy)
            } else {
                Label("使用中", systemImage: "checkmark.circle").foregroundStyle(.secondary)
            }
            Button("\(choice.label) を削除", role: .destructive) { confirm(.decoder(choice)) }
                .disabled(model.busy)
        } else {
            Button { model.downloadDecoder(choice) } label: {
                Label(choice.label + (partial == nil ? " をダウンロード" : " のダウンロードを再開"),
                      systemImage: "arrow.down.circle")
            }.disabled(model.busy)
            if let partial {
                Button("一時ファイルを削除（\(formatBytes(partial))）", role: .destructive) {
                    confirm(.decoder(choice))
                }.disabled(model.busy)
            }
        }
    }

    private var progressRow: some View {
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
    }

    private func confirm(_ item: Removal) {
        removal = item
        confirming = true
    }

    private func formatBytes(_ value: UInt64?) -> String {
        guard let value else { return "取得できません" }
        return ByteCountFormatter.string(fromByteCount: Int64(clamping: value), countStyle: .file)
    }
}
