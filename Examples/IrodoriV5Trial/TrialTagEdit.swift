import IrodoriTTSV5
import Foundation

/// Editing operations for both the synthesis prompt and the reference script.
struct TrialTagEdit {
    enum Action {
        case scope(IrodoriV5Scope)
        case tone(String)
        case event(String)
        case clear
    }

    let text: String
    let selection: Range<String.Index>?

    private var target: Range<String.Index> {
        if let selection, !selection.isEmpty { return selection }
        return text.startIndex..<text.endIndex
    }

    private var tags: [Range<String.Index>] { IrodoriV5Markup.matches(in: text) }

    private var removable: [Range<String.Index>] {
        tags.filter { range in
            let tag = text[range]
            return tag.first == "<" || (IrodoriV5Markup.tones + IrodoriV5Markup.events).contains {
                $0.value == tag.dropFirst().dropLast()
            }
        }
    }

    var canClear: Bool { !removable.isEmpty }

    func encloses(_ scope: IrodoriV5Scope) -> Bool { wrapper(for: scope) != nil }

    // Allow removing one layer without clearing the other effects on the same words.
    private func wrapper(for scope: IrodoriV5Scope) -> Range<String.Index>? {
        var body = text[target]
        if text[..<body.startIndex].hasSuffix(scope.open), text[body.endIndex...].hasPrefix(scope.close),
           !body.contains(scope.close) {
            return text.index(body.startIndex, offsetBy: -scope.open.count)..<text.index(body.endIndex, offsetBy: scope.close.count)
        }
        while !body.isEmpty {
            if body.first == "[", let tone = IrodoriV5Markup.tones.first(where: { body.hasPrefix("[\($0.value)]") }) {
                body = body.dropFirst(tone.value.count + 2)
                continue
            }
            guard let outer = IrodoriV5Scope.allCases.first(where: { body.hasPrefix($0.open) && body.hasSuffix($0.close) })
            else { break }
            let inner = body.dropFirst(outer.open.count).dropLast(outer.close.count)
            guard !inner.contains(outer.close) else { break }
            if scope == outer { return body.startIndex..<body.endIndex }
            body = inner
        }
        return nil
    }

    func applying(_ action: Action) throws -> TrialTagEdit {
        var range = target
        var replacement: String
        var caret = 0
        switch action {
        case .clear:
            var result = text
            for tag in removable.reversed() { result.removeSubrange(tag) }
            return TrialTagEdit(text: result, selection: nil)
        case let .scope(scope):
            if let wrapped = wrapper(for: scope) {
                range = wrapped
                replacement = String(text[range].dropFirst(scope.open.count).dropLast(scope.close.count))
                caret = replacement.count
            } else {
                var content = text[range]
                if scope == .fast || scope == .slow {
                    let opposite: IrodoriV5Scope = scope == .fast ? .slow : .fast
                    if let previous = wrapper(for: opposite) {
                        range = previous
                        content = text[range].dropFirst(opposite.open.count).dropLast(opposite.close.count)
                    }
                }
                replacement = scope.open + content + scope.close
                caret = scope.open.count + content.count
            }
        case let .tone(value):
            let start = range.lowerBound
            // A new tone at the same point replaces the previous preset.
            if let old = IrodoriV5Markup.tones.first(where: { text[start...].hasPrefix("[\($0.value)]") }) {
                range = start..<text.index(start, offsetBy: old.value.count + 2)
            } else { range = start..<start }
            replacement = "[\(value)]"
            caret = replacement.count
        case let .event(value):
            let start = selection?.lowerBound ?? text.startIndex
            range = start..<start
            replacement = "[\(value)]"
            caret = replacement.count
        }
        if tags.contains(where: { tag in
            [range.lowerBound, range.upperBound].contains { tag.lowerBound < $0 && $0 < tag.upperBound }
        }) {
            throw IrodoriV5Error.input("タグの途中を避けて、読み上げる部分を選んでください。")
        }
        let offset = text.distance(from: text.startIndex, to: range.lowerBound) + caret
        let result = text.replacingCharacters(in: range, with: replacement)
        if case .scope = action, selection?.isEmpty == false {
            // A selection that crosses an existing scope must not leave crossed tags.
            try IrodoriV5Markup.validate(result)
        }
        let point = result.index(result.startIndex, offsetBy: min(offset, result.count))
        return TrialTagEdit(text: result, selection: point..<point)
    }
}
