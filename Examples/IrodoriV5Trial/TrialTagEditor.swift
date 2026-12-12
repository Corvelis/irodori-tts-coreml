import IrodoriTTSV5
import SwiftUI

private extension IrodoriV5Scope {
    var title: String {
        switch self {
        case .whisper: return "ささやき"
        case .soft: return "やわらかく"
        case .slow: return "ゆっくり"
        case .fast: return "早口"
        case .forceful: return "力強く"
        case .emphasis: return "強調"
        case .stress: return "強いアクセント"
        }
    }
}

struct TrialTagEditor: View {
    let title: String
    @Binding var text: String
    let background: Color
    @State private var selection: TextSelection?
    @State private var saved: TrialTagEdit?
    @State private var warning: String?

    // Opening a menu can relinquish editor focus. Reuse the previous selection
    // only while its indices still belong to the same text.
    private var edit: TrialTagEdit {
        if let saved, saved.text == text { return saved }
        return TrialTagEdit(text: text, selection: nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if edit.canClear {
                    Button("タグを外す") { apply(.clear) }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                        .accessibilityHint("この文章に付けたすべての定型タグを外します。")
                }
            }
            TextEditor(text: $text, selection: $selection)
                .frame(height: edit.canClear ? 94 : 74)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(background, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel(title)
                .onChange(of: selection) { _, value in
                    guard let value, case .selection(let range) = value.indices,
                          range.lowerBound.samePosition(in: text) != nil,
                          range.upperBound.samePosition(in: text) != nil else { return }
                    saved = TrialTagEdit(text: text, selection: range)
                    warning = nil
                }
                .onChange(of: text) { _, _ in warning = nil }
            HStack(spacing: 10) {
                Menu {
                    Section(edit.selection?.isEmpty == false ? "選択した部分に適用" : "文章全体に適用") {
                        ForEach(IrodoriV5Scope.allCases, id: \.self) { scope in
                            Button {
                                apply(.scope(scope))
                            } label: {
                                let label = "\(scope.title)（\(scope.rawValue)）"
                                if edit.encloses(scope) { Label(label, systemImage: "checkmark") }
                                else { Text(label) }
                            }
                        }
                    }
                    Menu("感情・話し方") {
                        ForEach(IrodoriV5Markup.tones, id: \.value) { preset in
                            Button(preset.title) { apply(.tone(preset.value)) }
                        }
                    }
                    Menu("間・息・笑い") {
                        ForEach(IrodoriV5Markup.events, id: \.value) { preset in
                            Button(preset.title) { apply(.event(preset.value)) }
                        }
                    }
                } label: {
                    Label("タグを選ぶ", systemImage: "tag")
                }
                .fixedSize()
                Button { apply(.scope(.whisper)) } label: {
                    Label("ささやき", systemImage: edit.encloses(.whisper) ? "checkmark.circle.fill" : "ear")
                }
                .accessibilityLabel("ささやき（whisper）")
            }
            .buttonStyle(.bordered)
            .font(.subheadline)
            if let warning {
                Text(warning).font(.footnote).foregroundStyle(.red)
            } else {
                Text(edit.selection?.isEmpty == false
                     ? "選択した部分に適用します。間や息は選択部分の直前に入ります。"
                     : "一部だけ変えるには文字を選択。間や息はカーソル位置に入ります。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func apply(_ action: TrialTagEdit.Action) {
        do {
            let result = try edit.applying(action)
            text = result.text
            saved = result
            selection = result.selection.map { TextSelection(range: $0) }
            warning = nil
        } catch { warning = error.localizedDescription }
    }
}
