import XCTest
import IrodoriTTSV5

final class SessionTests: XCTestCase {
    func testChangingDraftKeepsBothDiTPlansAndRespectsSeed() async throws {
        guard #available(macOS 15, iOS 18, *),
              let path = ProcessInfo.processInfo.environment["IRODORI_V5_TEST_MODELS"] else {
            throw XCTSkip("Provide a local INT8 and PDD2 installation")
        }
        let root = URL(fileURLWithPath: path)
        let config = IrodoriV5Distillation(directory: root.deletingLastPathComponent().appendingPathComponent("DeNA"),
                                           generator: .pdd2, decoder: .w384, accelerated: true)
        guard config.isInstalled, config.flexibleDecoder != nil else { throw XCTSkip("Missing w384 extension") }
        let engine = IrodoriV5Engine(modelDirectory: root, distillation: config)
        let medium = IrodoriV5Request(text: "今日はいい天気なので、近くの公園まで散歩に行きましょう。")
        let short = IrodoriV5Request(text: "今日はいい天気です。")
        _ = try await engine.preloadFirstSegment(medium) { _ in }
        let initial = try await engine.synthesize(short)
        XCTAssertEqual(initial.metrics.loadMS, 0)
        XCTAssertEqual(initial.metrics.flexibleDecoderUsed, true)
        try await engine.prepareInput(medium)
        let normal = try await engine.synthesize(medium)
        XCTAssertEqual(normal.metrics.loadMS, 0)
        XCTAssertNotEqual(normal.samples.count, initial.samples.count)
        try await engine.prepareInput(short)
        let other = try await engine.synthesize(.init(text: short.text, seed: short.seed + 1))
        XCTAssertEqual(other.metrics.loadMS, 0)
        XCTAssertNotEqual(initial.samples, other.samples)
        let restored = try await engine.synthesize(short)
        XCTAssertEqual(initial.samples, restored.samples)
    }


    func testPreloadWarmsOnlyFirstSegmentAndPreservesFullSynthesis() async throws {
        guard #available(macOS 15, iOS 18, *),
              let models = ProcessInfo.processInfo.environment["IRODORI_V5_TEST_MODELS"] else {
            throw XCTSkip("Set IRODORI_V5_TEST_MODELS to a local v5 model folder")
        }
        let engine = IrodoriV5Engine(modelDirectory: URL(fileURLWithPath: models))
        let request = IrodoriV5Request(text: String(repeating: "今日はいい天気なので、近くの公園まで散歩に行きましょう。", count: 6))
        let progress = StageLog()
        let ready = try await engine.preloadFirstSegment(request) { progress.append($0) }
        XCTAssertEqual(ready.segments, 1)
        XCTAssertEqual(progress.stages, [.preparing, .text, .generation, .decoder(0), .decoder(1), .decoder(2), .decoder(3)])
        let full = try await engine.synthesize(request)
        XCTAssertGreaterThan(full.metrics.segments, 1)
        XCTAssertGreaterThan(full.metrics.audioSeconds, ready.audioSeconds)
        let cancelled = Task {
            try await engine.preloadFirstSegment(request) { stage in
                if stage == .text { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await cancelled.value
            XCTFail("Cancelled preload unexpectedly completed")
        } catch is CancellationError {}
        let retry = try await engine.preloadFirstSegment(request) { _ in }
        XCTAssertEqual(retry.latentFrames, ready.latentFrames)
    }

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

private final class StageLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [IrodoriV5PreloadStage] = []
    func append(_ stage: IrodoriV5PreloadStage) { lock.withLock { values.append(stage) } }
    var stages: [IrodoriV5PreloadStage] { lock.withLock { values } }
}
