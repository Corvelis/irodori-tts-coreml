import SwiftUI

/// Available even before installation and after removing a downloaded model.
struct LicenseButton: View {
    @State private var showingLicenses = false

    var body: some View {
        Button { showingLicenses = true } label: {
            Label("利用条件とライセンス", systemImage: "doc.text")
        }
        .sheet(isPresented: $showingLicenses) {
            LicenseView()
        }
    }
}

private struct LicenseView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("音声の利用条件") {
                    Text("他の人の声を再現するには、本人の明示的な同意が必要です。録音の利用許可も確認してください。")
                    Text("本人に無断でなりすましたり、人を欺く目的や誤情報を広める目的で合成音声を作ったりしないでください。")
                    Text("参照音声がなくても、実在する人に似た声が偶然生成されることがあります。利用者の責任で法令と他者の権利を守ってください。")
                    Link("元モデルの利用条件を開く", destination: URL(string: "https://huggingface.co/Aratako/Irodori-TTS-v5-Small-MF#ethical-restrictions")!)
                }
                Section("Irodori TTS v5 Small MF · INT8 / FP16") {
                    document("モデルの出典と変換内容", "V5/NOTICE")
                    document("Irodori TTS・日本語版 Semantic-DACVAE", "LICENSES/MIT.txt", "MIT")
                    document("ModernBERT Japanese", "LICENSES/ModernBERT-MIT.txt", "MIT")
                    document("Meta DACVAE", "LICENSES/Apache-2.0.txt", "Apache 2.0")
                    document("Descript Audio Codec", "LICENSES/Descript-MIT.txt", "MIT")
                    document("変換元のバージョンと設定", "V5/provenance.json")
                }
                Section("Aratako Fast Decoder · 24 kHz") {
                    Text("非公式の試用版です。音声復元部を Core ML に変換しました。Fast Decoder は FP16 で推論し、波形の復元に Accelerate を使用します。")
                    Link("Aratako · Fast Decoder", destination: URL(string: "https://huggingface.co/Aratako/Semantic-DACVAE-Japanese-32dim-Fast-Decoder")!)
                    document("Fast Decoder の出典と変更", "LICENSES/FastDecoder-NOTICE.txt")
                    document("Aratako", "LICENSES/MIT.txt", "MIT")
                    document("上流由来部分", "LICENSES/Apache-2.0.txt", "Apache 2.0")
                }
                Section("DeNA · PDD2 と追加モデル") {
                    document("PDD2 単体版の出典", "LICENSES/PDD2-NOTICE.txt")
                    document("PDD2 単体版の変換情報", "LICENSES/PDD2-provenance.json")
                    Text("PDD の重みは INT8、48 kHz の蒸留デコーダーは FP16 に変換しています。")
                    document("DeNA版の出典と変換内容", "LICENSES/DeNA-NOTICE.txt")
                    document("PDD 2ステップ", "LICENSES/DeNA-PDD2.txt", "MIT")
                    document("PDD 4ステップ", "LICENSES/DeNA-PDD4.txt", "MIT")
                    document("蒸留デコーダー", "LICENSES/DeNA-Decoder.txt", "MIT / Apache 2.0")
                    Link("PDD 2ステップ", destination: URL(string: "https://huggingface.co/dena-ai/Irodori-TTS-v5-Small-PDD-2step")!)
                    Link("PDD 4ステップ", destination: URL(string: "https://huggingface.co/dena-ai/Irodori-TTS-v5-Small-PDD-4step")!)
                    Link("蒸留デコーダー", destination: URL(string: "https://huggingface.co/dena-ai/Semantic-DACVAE-Japanese-32dim-Distilled-Decoder")!)
                }
                Section("サンプルアプリと Swift SDK") {
                    document("アプリと SDK のライセンス", "LICENSE", "Apache 2.0")
                    document("著作権表示と変更内容", "NOTICE")
                    document("第三者の権利表示", "THIRD_PARTY_NOTICES.md")
                    document("AudioSeal（v4.1 用）", "LICENSES/AudioSeal-MIT.txt", "MIT")
                }
            }
            .navigationTitle("利用条件とライセンス")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("閉じる") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, idealWidth: 580, minHeight: 420, idealHeight: 590)
        #endif
    }

    private func document(_ title: String, _ file: String, _ license: String? = nil) -> some View {
        NavigationLink {
            LicenseDocument(title: title, file: file)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                if let license {
                    Text(license).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct LicenseDocument: View {
    let title: String
    let file: String
    @State private var text: String?

    var body: some View {
        ScrollView {
            Text(verbatim: text ?? "")
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            guard text == nil else { return }
            if let url = Bundle.main.resourceURL?.appendingPathComponent(file),
               let contents = try? String(contentsOf: url, encoding: .utf8) {
                text = contents
            } else {
                text = "同梱文書を開けませんでした（" + file + "）。"
            }
        }
    }
}
