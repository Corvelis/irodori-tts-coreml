import XCTest
@testable import IrodoriTTSV5

final class TokenizerTests: XCTestCase {
    func testUnigramLookupPreservesDistinctUTF8Entries() throws {
        // The last two entries must not overwrite the precomposed spellings.
        let fixture = #"""
        {
          "model": {
            "type":"Unigram", "unk_id":0,
            "vocab":[["<unk>",0],["<s>",0],["です",-1],["で",-2],["す",-3],
                     ["<0x41>",-4],["て\u3099",-6],["て\u3099す",-7]]
          },
          "pre_tokenizer":{"prepend_scheme":"never","replacement":"▁"},
          "added_tokens":[{"content":"<whisper>","id":8},{"content":"</whisper>","id":9}]
        }
        """#
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data(fixture.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let tokenizer = try V5PlainTextTokenizer(url: url)
        XCTAssertEqual(tokenizer.encode("です"), [1, 2])
        XCTAssertEqual(tokenizer.encode("て\u{3099}す"), [1, 2])
        XCTAssertEqual(tokenizer.encode("で"), [1, 3])
        XCTAssertEqual(tokenizer.encode("Aです"), [1, 5, 2])
        XCTAssertEqual(try tokenizer.encode("<whisper>です</whisper>", delivery: .markup), [1, 8, 2, 9])
    }

    func testV5JapaneseTokenIDs() throws {
        guard let directory = ProcessInfo.processInfo.environment["IRODORI_V5_TEST_MODELS"] else {
            throw XCTSkip("Set IRODORI_V5_TEST_MODELS to a local v5 model folder")
        }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("tokenizer.json")
        let tokenizer = try V5PlainTextTokenizer(url: url)
        // Expected IDs from the v5 Small MF tokenizer, with BOS and no EOS.
        XCTAssertEqual(tokenizer.encode("今日はいい天気です"), [1, 1707, 89754, 355])
        XCTAssertEqual(tokenizer.encode("そうですその通りです"), [1, 2090, 31466, 355])
        XCTAssertEqual(tokenizer.encode("そうです、その通りです。"), [1, 2090, 275, 31466, 355, 278])
        XCTAssertEqual(tokenizer.encode("だす"), [1, 21183])
        let entries = ["が": 306, "で": 311, "です": 355, "だ": 670, "ド": 1180,
                       "ご": 1191, "ジ": 2190, "バ": 2289, "デ": 2438, "ブ": 2575,
                       "パ": 2720, "ビ": 2911, "グ": 3156, "プ": 3282, "ど": 4043]
        for (text, id) in entries {
            XCTAssertEqual(tokenizer.encode(text), [1, id], text)
            XCTAssertEqual(tokenizer.encode(text.decomposedStringWithCanonicalMapping), [1, id], text)
        }
    }
}
