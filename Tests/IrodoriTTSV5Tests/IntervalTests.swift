#if arch(arm64)
import CoreML
import XCTest
@testable import IrodoriTTSV5

final class IntervalTests: XCTestCase {
    @available(macOS 15, iOS 18, *)
    func testDurationAcrossTextEdits() throws {
        guard let directory = ProcessInfo.processInfo.environment["IRODORI_V5_TEST_MODELS"] else {
            throw XCTSkip("Provide local INT8 and PDD2 speed models.")
        }
        let base = URL(fileURLWithPath: directory)
        let root = base.deletingLastPathComponent().appendingPathComponent("DeNA/PDD2")
        let url = root.appendingPathComponent("duration-speed.mlmodelc")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("Missing duration model.") }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuAndNeuralEngine
        let fast = try TrialDuration(url: base.appendingPathComponent("duration-weights.f32"))
        let cpu = try TrialDuration(url: base.appendingPathComponent("duration-weights.f32"))
        fast.install(try MLModel(contentsOf: url, configuration: cfg))
        cfg.functionName = "text64"
        let encoder = try MLModel(contentsOf: root.appendingPathComponent("text-speed.mlmodelc"), configuration: cfg)
        let tokenizer = try V5PlainTextTokenizer(url: base.appendingPathComponent("tokenizer.json"))
        let table = try TrialEmbeddings(url: base.appendingPathComponent("text-embeddings.f2"))
        let prompts = ["こんにちは。", "今日はいい天気ですね。", "そうです、その通りです。",
                       "明日は晴れるでしょうか。", "あしたの朝、早めに出かけたいな。"]
        for prompt in prompts + Array(prompts.reversed()) {
            try autoreleasepool {
                let ids = try tokenizer.encode(prompt, delivery: .plain)
                let condition = try table.encode(ids, with: encoder, slots: 64)
                let expected = try cpu.predict(text: condition, speaker: nil, style: nil)
                let actual = try fast.predict(text: condition, speaker: nil, style: nil)
                XCTAssertEqual(actual.rounded(.toNearestOrEven), expected.rounded(.toNearestOrEven))
            }
        }
    }
}
#endif
