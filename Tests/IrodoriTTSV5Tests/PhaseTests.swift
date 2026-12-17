#if arch(arm64)
import XCTest
@testable import IrodoriTTSV5

final class PhaseTests: XCTestCase {
    func testSeparatePhaseWeightsAndMissingWidths() throws {
        let fs = FileManager.default
        let folder = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fs.removeItem(at: folder) }
        for n in [32, 48, 56] {
            let model = folder.appendingPathComponent("pad384f\(n).mlmodelc")
            try fs.createDirectory(at: model.appendingPathComponent("weights"), withIntermediateDirectories: true)
            for name in ["model.mil", "coremldata.bin"] {
                try Data([1]).write(to: model.appendingPathComponent(name))
            }
        }
        let packed = folder.appendingPathComponent("pad384f48.mlmodelc/weights/weight.bin")
        let other = folder.appendingPathComponent("pad384f56.mlmodelc/weights/weight.bin")
        try Data([1, 2]).write(to: packed)
        try Data([3, 4]).write(to: other)
        for _ in 0..<2 {
            let paths = TrialModels.resolvePads(in: folder, sharing: packed)
            XCTAssertEqual(paths.keys.sorted(), ["pad384f32", "pad384f48"])
            XCTAssertEqual(try Data(contentsOf: other), Data([3, 4]))
        }
    }

    @available(macOS 15, iOS 18, *)
    func testDurationReuseAndInvalidation() throws {
        guard let path = ProcessInfo.processInfo.environment["IRODORI_TEST_DURATION"] else {
            throw XCTSkip("Provide duration-weights.f32 to exercise the trained predictor.")
        }
        let url = URL(fileURLWithPath: path)
        let cached = try TrialDuration(url: url)
        let voice = (0..<768).map { sin(Float($0)) }
        let style = (0..<512).map { cos(Float($0)) }
        let pairs: [([Float]?, [Float]?)] = [(nil,nil),(nil,nil),(voice,nil),(voice,style),
                                              (voice,style),(nil,style),(nil,nil)]
        for (i, pair) in pairs.enumerated() {
            let input = (0..<512*(i+1)).map { sin(Float($0) * 0.3) }
            let fresh = try TrialDuration(url: url)
            func predict(_ d: TrialDuration) -> Float {
                d.rawPrediction(text: input, tokens: i+1, speaker: pair.0, style: pair.1)
            }
            XCTAssertEqual(predict(cached).bitPattern, predict(fresh).bitPattern)
        }
    }
}
#endif

#if arch(arm64)
extension PhaseTests {
    @available(macOS 15, iOS 18, *)
    func testFastTextSurvivesLengthAndVoiceChanges() async throws {
        guard let directory = ProcessInfo.processInfo.environment["IRODORI_V5_TEST_MODELS"] else {
            throw XCTSkip("Provide an INT8 installation with the PDD2 speed pack.")
        }
        let root = URL(fileURLWithPath: directory)
        let ext = root.deletingLastPathComponent().appendingPathComponent("DeNA")
        guard IrodoriV5Distillation.hasFastText(in: ext) else { throw XCTSkip("Missing PDD2 speed pack") }
        let choice = IrodoriV5Distillation(directory: ext, generator: .pdd2, decoder: .w384, accelerated: true, fastText: true)
        XCTAssertTrue(choice.fastText)
        XCTAssertFalse(IrodoriV5Distillation(directory: ext, generator: .pdd4, decoder: .w384,
                                            accelerated: true, fastText: true).fastText)
        let engine = IrodoriV5Engine(modelDirectory: root, distillation: choice)
        let short = IrodoriV5Request(text: "今日はいい天気です。")
        let long = IrodoriV5Request(text: String(repeating: "今日はいい天気なので、近くの公園まで散歩に行きましょう、", count: 3) + "どうですか？")
        let tokenizer = try V5PlainTextTokenizer(url: root.appendingPathComponent("tokenizer.json"))
        XCTAssertGreaterThan(try tokenizer.encode(long.text, delivery: .plain).count, 32)
        _ = try await engine.preloadFirstSegment(short) { _ in }
        let first = try await engine.synthesize(short)
        let ref = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        try first.writeWAV(to: ref)
        defer { try? FileManager.default.removeItem(at: ref) }
        for q in [long, short, long, short] {
            let r = try await engine.synthesize(q)
            XCTAssertEqual(r.metrics.loadMS, 0)
            XCTAssertTrue(r.samples.allSatisfy(\.isFinite))
        }
        _ = try await engine.synthesize(.init(text: "明日は晴れるでしょうか。", style: "穏やかに。", referenceURL: ref))
        let voice = try await engine.synthesize(.init(text: "こんにちは。", style: "穏やかに。", referenceURL: ref))
        XCTAssertTrue(voice.samples.allSatisfy(\.isFinite))
        XCTAssertEqual(voice.metrics.loadMS, 0)
        let restored = try await engine.synthesize(short)
        XCTAssertEqual(restored.samples, first.samples)
        XCTAssertEqual(restored.metrics.loadMS, 0)
    }
}
#endif
