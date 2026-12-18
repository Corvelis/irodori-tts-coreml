#if arch(arm64)
import XCTest
@testable import IrodoriTTSV5

final class StandalonePDD2Tests: XCTestCase {
    func testStageStandaloneUsesHardLinksAndRefusesOverwrite() throws {
        guard let directory = ProcessInfo.processInfo.environment["IRODORI_V5_TEST_MODELS"] else {
            throw XCTSkip("Set the local INT8 model path")
        }
        let base = URL(fileURLWithPath: directory, isDirectory: true)
        let ext = base.deletingLastPathComponent().appendingPathComponent("DeNA")
        guard IrodoriV5Distillation.hasFastText(in: ext) else { throw XCTSkip("Needs PDD2") }
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let destination = parent.appendingPathComponent("Models-PDD2")
        func stage() throws {
            try IrodoriV5Distillation.stageStandalonePDD2(base: base, extensionRoot: ext, destination: destination)
        }
        try stage()
        XCTAssertNotNil(IrodoriV5Distillation.standalonePDD2(at: destination))
        XCTAssertThrowsError(try stage())
        let item = "text-embeddings.f2"
        let left = try FileManager.default.attributesOfItem(atPath: base.appendingPathComponent(item).path)
        let right = try FileManager.default.attributesOfItem(atPath: destination.appendingPathComponent(item).path)
        XCTAssertEqual(left[.systemFileNumber] as? NSNumber, right[.systemFileNumber] as? NSNumber)
        XCTAssertLessThan(IrodoriV5ModelBundle.installedBytes(at: destination),
                          IrodoriV5ModelBundle.installedBytes(at: base))
        try FileManager.default.removeItem(at: destination.appendingPathComponent(item))
        XCTAssertNil(IrodoriV5Distillation.standalonePDD2(at: destination))
        XCTAssertTrue(FileManager.default.fileExists(atPath: base.appendingPathComponent(item).path))
    }

    @available(iOS 18, macOS 15, *)
    func testCompactDecoderWindows() {
        for frames in 13...256 {
            let windows = TrialDecoder.flexibleWindows(frames: frames, widths: [48, 80])
            var cursor = 0
            for w in windows {
                XCTAssertEqual(w.left + w.skip, cursor)
                XCTAssertGreaterThan(w.count, 0)
                XCTAssertLessThanOrEqual(w.width, 80)
                XCTAssertLessThanOrEqual(w.left + w.width, frames)
                XCTAssertTrue(cursor == 0 || w.skip >= 9)
                cursor += w.count
                XCTAssertTrue(cursor == frames || w.width - w.skip - w.count >= 9)
            }
            XCTAssertEqual(cursor, frames)
        }
    }

    func testRejectIncompleteStandalonePack() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("text-speed.mlmodelc"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(IrodoriV5Distillation.standalonePDD2(at: root))
    }

    @available(iOS 18, macOS 15, *)
    func testStandaloneAndMemoryModes() async throws {
        guard let directory = ProcessInfo.processInfo.environment["IRODORI_V5_TEST_PDD2"] else {
            throw XCTSkip("Provide a standalone PDD2 folder")
        }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("decoder-stage1.mlmodelc").path))
        let choice = try XCTUnwrap(IrodoriV5Distillation.standalonePDD2(at: root))
        XCTAssertTrue(choice.fastText && choice.compactMemory && choice.standalone)
        let compactModels = try TrialModels(root: root, distillation: choice)
        XCTAssertEqual(compactModels.padWidths, [48, 80])
        let short = IrodoriV5Request(text: "今日はいい天気です。")
        let long = IrodoriV5Request(text: String(repeating: "今日はいい天気なので、近くの公園まで散歩に行きましょう、", count: 3) + "どうですか？")
        let engine = IrodoriV5Engine(modelDirectory: root)
        _ = try await engine.preloadFirstSegment(short) { _ in }
        let first = try await engine.synthesize(short)
        XCTAssertEqual(first.metrics.loadMS, 0)
        XCTAssertTrue(first.metrics.flexibleDecoderUsed == true)
        for q in [long, short, long, short] {
            let result = try await engine.synthesize(q)
            XCTAssertEqual(result.metrics.loadMS, 0)
            if q == short { XCTAssertEqual(first.samples, result.samples) }
        }
        await engine.unload()
        let speed = try XCTUnwrap(IrodoriV5Distillation.standalonePDD2(at: root, compactMemory: false))
        let fullModels = try TrialModels(root: root, distillation: speed)
        XCTAssertEqual(fullModels.padWidths, [32, 48, 56, 64, 80, 120])
        let second = IrodoriV5Engine(modelDirectory: root, distillation: speed)
        _ = try await second.preloadFirstSegment(short) { _ in }
        let faster = try await second.synthesize(short)
        XCTAssertEqual(faster.samples.count, first.samples.count)
        XCTAssertEqual(faster.metrics.loadMS, 0)
    }
}
#endif
