import Foundation

enum V5Delivery: Sendable, Equatable {
    case plain
    case tagged(String)
    case whisper
    case markup
}

/// V5 uses single vocabulary entries for scoped tags. Descriptions in square
/// brackets stay in the Unigram input, including their surrounding punctuation.
public enum IrodoriV5Scope: String, CaseIterable, Sendable {
    case whisper, soft, slow, fast, forceful, emphasis, stress

    public var open: String { "<\(rawValue)>" }
    public var close: String { "</\(rawValue)>" }
}

public struct IrodoriV5Markup {
    public static let tones: [(title: String, value: String)] = [
        ("にこやかに", "warm, smiling tone"), ("元気に", "cheerful, energetic"),
        ("楽しそうに", "amused, smiling tone"), ("からかうように", "playful, teasing"),
        ("優しく安心させる", "gentle, reassuring"), ("落ち着いた語り", "calm, measured narration"),
        ("照れながら", "shy, hesitant"), ("びっくりして", "startled, breathy"),
        ("心配そうに", "gentle, concerned"), ("厳しく", "stern"),
        ("しょんぼり", "sad, subdued"), ("ほっとして", "relieved"),
        ("疑いながら", "skeptical"), ("緊張して", "tense"),
        ("戸惑いながら", "confused, hesitant"), ("すねて", "sulky"),
    ]
    public static let events: [(title: String, value: String)] = [
        ("短い間", "brief pause"), ("間を置く", "pause"), ("長い間", "long pause"),
        ("息を吸う", "soft inhalation"), ("息を吐く", "soft exhale"),
        ("小さく笑う", "soft breathy giggle"), ("くすっと笑う", "soft breathy chuckle"),
        ("ため息", "soft breathy sigh"), ("息をのむ", "sharp gasp"),
    ]
    private static let scopes = IrodoriV5Scope.allCases.map(\.rawValue).joined(separator: "|")
    static let scopedPattern = try! NSRegularExpression(pattern: "</?(?:\(scopes))>")
    private static let pattern = try! NSRegularExpression(
        pattern: "</?(?:\(scopes))>|" + #"\[(?!n\])[a-zA-Z][a-zA-Z ,.'’!?-]*\]"#)

    public static func matches(in text: String) -> [Range<String.Index>] {
        guard text.contains("<") || text.contains("[") else { return [] }
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text) }
    }

    public static func validate(_ text: String) throws { _ = try Self(text) }

    // Each spoken character points into the original string. Splitters see
    // only the spoken text. A cut reopens active scopes, keeps a delivery
    // preset in effect, and leaves breaths and pauses at their original point.
    private struct Span {
        var start: String.Index
        var end: String.Index
        var prefix: String
        var suffix: String
    }
    private let source: String
    private(set) var spoken = ""
    private var spans: [String.Index: Span] = [:]

    init(_ text: String) throws {
        source = text
        var stack: [IrodoriV5Scope] = []
        var cursor = text.startIndex
        var pending: (String.Index, String)?
        var tone = ""
        var last: String.Index?
        func appendText(until end: String.Index) {
            let prefix = stack.map(\.open).joined()
            let suffix = stack.reversed().map(\.close).joined()
            for index in text[cursor..<end].indices {
                let character = text[index]
                if character.isWhitespace && pending != nil { continue }
                let key = spoken.endIndex
                spoken.append(character)
                spans[key] = Span(start: pending?.0 ?? index, end: text.index(after: index),
                                  prefix: pending?.1 ?? (prefix + tone), suffix: suffix)
                pending = nil
                last = key
            }
        }
        for range in Self.matches(in: text) {
            appendText(until: range.lowerBound)
            let tag = text[range]
            if tag.first == "[" {
                let isTone = Self.tones.contains { $0.value == tag.dropFirst().dropLast() }
                if pending == nil { pending = (range.lowerBound, stack.map(\.open).joined() + (isTone ? "" : tone)) }
                if isTone { tone = String(tag) }
            } else if tag.hasPrefix("</") {
                guard let scope = stack.popLast(), scope.close == tag else {
                    throw IrodoriV5Error.input("タグ \(tag) の位置を確認してください。開いた順と逆の順に閉じてください。")
                }
            } else if let scope = IrodoriV5Scope(rawValue: String(tag.dropFirst().dropLast())) {
                stack.append(scope)
            }
            cursor = range.upperBound
        }
        appendText(until: text.endIndex)
        if let scope = stack.last { throw IrodoriV5Error.input("\(scope.open) を閉じる \(scope.close) が必要です。") }
        guard let last, !spoken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw IrodoriV5Error.input("タグのほかに、読み上げる文章を入力してください。")
        }
        // An event at the end belongs to the final segment.
        if pending != nil {
            spans[last]?.end = text.endIndex
            spans[last]?.suffix = ""
        }
    }

    func render(_ part: Substring) -> String {
        guard !part.isEmpty, let first = spans[part.startIndex],
              let last = spans[part.index(before: part.endIndex)] else { return "" }
        return first.prefix + source[first.start..<last.end] + last.suffix
    }
}

/// The v4.1 bridge's Unigram search with the v5 plain-text normalization rules.
final class V5PlainTextTokenizer {
    struct Piece {
        let id: Int
        let score: Double
    }

    // Swift String keys merge canonically equivalent spellings. The model
    // gives "です" and "て\u{3099}す" distinct IDs and unigram scores.
    private let pieces: [Data: Piece]
    private let maxPieceBytes: Int
    private let unknownScore: Double
    private let specialIDs: [String: Int]

    init(url: URL) throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = root["model"] as? [String: Any],
              model["type"] as? String == "Unigram", model["unk_id"] as? Int == 0,
              let rows = model["vocab"] as? [[Any]],
              let preTokenizer = root["pre_tokenizer"] as? [String: Any],
              preTokenizer["prepend_scheme"] as? String == "never",
              preTokenizer["replacement"] as? String == "▁" else { throw IrodoriV5Error.model("V5 tokenizer metadata") }
        var mapped = [Data: Piece](minimumCapacity: rows.count)
        var longest = 0
        var minimum = Double.infinity
        for (id, row) in rows.enumerated() {
            guard row.count == 2, let text = row[0] as? String, let score = row[1] as? Double else {
                throw IrodoriV5Error.model("V5 tokenizer vocabulary")
            }
            mapped[Data(text.utf8)] = Piece(id: id, score: score)
            longest = max(longest, text.utf8.count)
            minimum = min(minimum, score)
        }
        pieces = mapped
        maxPieceBytes = longest
        unknownScore = minimum - 10
        let added = root["added_tokens"] as? [[String: Any]] ?? []
        var ids: [String: Int] = [:]
        for token in added {
            if let name = token["content"] as? String, let id = token["id"] as? Int { ids[name] = id }
        }
        specialIDs = ids
    }

    private func normalize(_ source: String) -> String {
        var text = source
        for (from, to) in [("\t", " "), (#"\[n\]"#, ""), ("[n]", ""), ("　", " "), ("？", "?"),
                           ("！", "!"), ("♥", "♡"), ("●", "○"), ("◯", "○"), ("〇", "○")] {
            text = text.replacingOccurrences(of: from, with: to)
        }
        for (pattern, to) in [(#"[▼♀♂《》≪≫①②③④⑤⑥]"#, ""), (#"[˗‐‑‒⁃−]"#, "-"),
                              (#"[―⸺⸻]"#, "—"), (#"[⎯⏤─━]"#, ""), (#"[～〜]"#, "ー"), (#"…{3,}"#, "……")] {
            text = text.replacingOccurrences(of: pattern, with: to, options: .regularExpression)
        }
        let close: [Character: Character] = ["「": "」", "『": "』", "（": "）", "【": "】", "(": ")"]
        while let first = text.first, let last = text.last, text.count >= 2, close[first] == last {
            var depth = 0
            var encloses = true
            for index in text.indices {
                if text[index] == first { depth += 1 }
                if text[index] == last { depth -= 1 }
                if depth == 0 && index < text.index(before: text.endIndex) { encloses = false; break }
            }
            if !encloses || depth != 0 { break }
            text = String(text.dropFirst().dropLast())
        }
        return text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "...", with: "…")
            .replacingOccurrences(of: "..", with: "…")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "▁")
    }

    func chunks(_ text: String, tokenLimit: Int, delivery: V5Delivery = .plain) throws -> [String] {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let markup: IrodoriV5Markup?
        if case .markup = delivery { markup = try IrodoriV5Markup(source) } else { markup = nil }
        func render(_ part: Substring) -> String { markup?.render(part) ?? String(part) }
        var remaining = (markup?.spoken ?? source)[...]
        guard !remaining.isEmpty else { throw IrodoriV5Error.input("読み上げる文章を入力してください。") }
        var result: [String] = []
        while !remaining.isEmpty {
            let candidate = remaining.prefix(128)
            var end = candidate.endIndex
            if try encode(render(candidate), delivery: delivery).count > tokenLimit {
                let boundaries = Array(candidate.indices) + [candidate.endIndex]
                var lower = 0
                var upper = boundaries.count - 1
                while upper - lower > 1 {
                    let middle = (lower + upper) / 2
                    if try encode(render(candidate[..<boundaries[middle]]), delivery: delivery).count <= tokenLimit {
                        lower = middle
                    } else {
                        upper = middle
                    }
                }
                end = boundaries[lower]
            }
            guard end > remaining.startIndex else {
                throw IrodoriV5Error.input("読み上げる文章を短くしてください。")
            }
            if end < remaining.endIndex {
                let prefix = remaining[..<end]
                let halfway = prefix.index(prefix.startIndex, offsetBy: prefix.count / 2)
                // Finish a sentence when the token budget leaves room for a pause.
                let later = prefix[halfway...]
                if let pause = later.lastIndex(where: { "。！？!?\n".contains($0) })
                    ?? later.lastIndex(where: { "、,".contains($0) || $0.isWhitespace }) {
                    let afterPause = remaining.index(after: pause)
                    if try encode(render(remaining[..<afterPause]), delivery: delivery).count <= tokenLimit {
                        end = afterPause
                    }
                }
            }
            let chunk = render(remaining[..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty { result.append(chunk) }
            remaining = remaining[end...]
        }
        return result
    }

    static func shorterParts(_ text: String, delivery: V5Delivery) throws -> [String] {
        let markup: IrodoriV5Markup?
        if case .markup = delivery { markup = try IrodoriV5Markup(text) } else { markup = nil }
        let spoken = markup?.spoken ?? text
        guard spoken.count > 1 else { return [] }
        let split = durationSplit(in: spoken)
        return [spoken[..<split], spoken[split...]].map {
            (markup?.render($0) ?? String($0)).trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    static func durationSplit(in text: String) -> String.Index {
        let middle = text.index(text.startIndex, offsetBy: text.count / 2)
        let margin = text.count / 4
        let center = text.dropFirst(margin).dropLast(margin).dropLast()
        let pauseTests: [(Character) -> Bool] = [
            { "。！？!?\n".contains($0) }, { "、,".contains($0) || $0.isWhitespace },
        ]
        for isPause in pauseTests {
            if let nearest = center.indices.filter({ isPause(text[$0]) }).min(by: {
                abs(text.distance(from: middle, to: $0)) < abs(text.distance(from: middle, to: $1))
            }) {
                return text.index(after: nearest)
            }
        }
        return middle
    }

    // Chunk validation and encoding normally visit the same segment twice.
    // Compare bytes because markup boundaries are offsets in the original input.
    private var lastSegment: (text: String, delivery: V5Delivery, ids: [Int])?
    func encode(_ text: String, delivery: V5Delivery) throws -> [Int] {
        if let hit = lastSegment, hit.delivery == delivery, hit.text.utf8.elementsEqual(text.utf8) {
            return hit.ids
        }
        let ids = try segmentIDs(text, delivery: delivery)
        if text.utf8.count <= 2048 { lastSegment = (text, delivery, ids) }
        return ids
    }

    private func segmentIDs(_ text: String, delivery: V5Delivery) throws -> [Int] {
        switch delivery {
        case .plain:
            return encode(text)
        case let .tagged(tag):
            return encode("[\(tag)]\(text)")
        case .whisper:
            guard let open = specialIDs["<whisper>"], let close = specialIDs["</whisper>"] else {
                throw IrodoriV5Error.model("Irodori v5のささやき用トークンが見つかりません。")
            }
            var ids = encode(text)
            ids.insert(open, at: 1)
            ids.append(close)
            return ids
        case .markup:
            let normalized = normalize(text)
            var ids = [1]
            var start = normalized.startIndex
            for match in IrodoriV5Markup.scopedPattern.matches(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) {
                guard let range = Range(match.range, in: normalized),
                      let id = specialIDs[String(normalized[range])] else {
                    throw IrodoriV5Error.model("このモデルには指定したタグのトークンがありません。")
                }
                ids += unigram(normalized[start..<range.lowerBound])
                ids.append(id)
                start = range.upperBound
            }
            ids += unigram(normalized[start...])
            return ids
        }
    }

    func encode(_ text: String) -> [Int] {
        [1] + unigram(normalize(text)[...])
    }

    private func unigram(_ normalized: Substring) -> [Int] {
        guard !normalized.isEmpty else { return [] }
        let bytes = Array(normalized.utf8)
        let bounds = bytes.indices.filter { bytes[$0] & 0xc0 != 0x80 } + [bytes.count]
        var best = Array(repeating: -Double.infinity, count: bounds.count)
        var previous = Array(repeating: 0, count: bounds.count)
        var chosen = Array(repeating: 0, count: bounds.count)
        best[0] = 0
        for i in 0..<(bounds.count - 1) where best[i].isFinite {
            var hasSinglePiece = false
            for j in (i + 1)..<bounds.count {
                if bounds[j] - bounds[i] > maxPieceBytes { break }
                let key = Data(bytes[bounds[i]..<bounds[j]])
                guard let piece = pieces[key] else { continue }
                if j == i + 1 { hasSinglePiece = true }
                let score = best[i] + piece.score
                if score > best[j] { best[j] = score; previous[j] = i; chosen[j] = piece.id }
            }
            if !hasSinglePiece && best[i] + unknownScore > best[i + 1] {
                best[i + 1] = best[i] + unknownScore
                previous[i + 1] = i
                chosen[i + 1] = 0
            }
        }
        var result: [Int] = []
        var cursor = bounds.count - 1
        while cursor > 0 {
            if chosen[cursor] == 0 {
                for byte in bytes[bounds[previous[cursor]]..<bounds[cursor]].reversed() {
                    let key = Data(String(format: "<0x%02X>", byte).utf8)
                    result.append(pieces[key]?.id ?? 0)
                }
            } else { result.append(chosen[cursor]) }
            cursor = previous[cursor]
        }
        return Array(result.reversed())
    }
}
