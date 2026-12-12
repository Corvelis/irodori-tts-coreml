import XCTest
import IrodoriTTSV5

final class SessionTests: XCTestCase {
    func testPreloadAndConditionChanges() async throws {
        guard #available(macOS 15, iOS 18, *),
              let models = ProcessInfo.processInfo.environment["IRODORI_V5_TEST_MODELS"] else {
            throw XCTSkip("Set IRODORI_V5_TEST_MODELS to a local v5 model folder")
        }
        let engine = IrodoriV5Engine(modelDirectory: URL(fileURLWithPath: models), useWideDecoder: true)
        let text = "こんにちは。"
        let request = IrodoriV5Request(text: text, seed: 43)
        let ready = try await engine.preload(request)
        let original = try await engine.synthesize(request)
        XCTAssertEqual(ready.latentFrames, original.metrics.latentFrames)
        XCTAssertEqual(original.metrics.loadMS, 0)
        let other = try await engine.synthesize(.init(text: text, seed: 44))
        XCTAssertEqual(other.metrics.latentFrames, ready.latentFrames)
        XCTAssertNotEqual(original.samples, other.samples)

        let ref = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: ref) }
        try original.writeWAV(to: ref)
        let changes: [IrodoriV5Request] = [
            .init(text: text, style: "明るい声で。"),
            .init(text: text, referenceURL: ref),
            .init(text: "<whisper>こんにちは。</whisper>"),
            .init(text: "今日はいい天気なので、近くの公園まで散歩に行きましょう。"),
        ]
        for changed in changes {
            let response = try await engine.synthesize(changed)
            XCTAssertFalse(response.samples.isEmpty)
            XCTAssertTrue(response.samples.allSatisfy(\.isFinite))
            let restored = try await engine.synthesize(request)
            XCTAssertEqual(restored.metrics.latentFrames, original.metrics.latentFrames)
            XCTAssertEqual(restored.samples.count, original.samples.count)
        }
    }
}
