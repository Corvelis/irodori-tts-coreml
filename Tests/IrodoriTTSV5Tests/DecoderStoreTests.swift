import Foundation
import XCTest
@testable import IrodoriTTSV5

final class DecoderStoreTests: XCTestCase {
    private let files = FileManager.default
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    override func tearDownWithError() throws {
        if files.fileExists(atPath: folder.path) { try files.removeItem(at: folder) }
    }

    func testDefaultsAndOwnership() async throws {
        XCTAssertEqual(IrodoriV5Request(text: "テスト").decoder, .standard)
        XCTAssertEqual(IrodoriV5Decoder.standard.downloadBytes, 0)
        XCTAssertGreaterThan(IrodoriV5Decoder.fastANE.downloadBytes, 0)
        XCTAssertEqual(IrodoriV5Decoder.allCases, [.standard, .fastANE])
        let store = IrodoriV5ModelStore(directory: folder)
        let other = folder.appendingPathComponent("Fast-ANE")
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        do {
            try await store.removeDecoder(.fastANE)
            XCTFail("Unmanaged directory was removed")
        } catch IrodoriV5DownloadError.occupied {}
        XCTAssertTrue(files.fileExists(atPath: other.path))
        let target = folder.appendingPathComponent("UserContent")
        try files.moveItem(at: other, to: target)
        try files.createSymbolicLink(at: other, withDestinationURL: target)
        do { try await store.removeDecoder(.fastANE); XCTFail("Followed symbolic link") } catch {}
        XCTAssertNil(store.installedDecoder(.fastANE))
        XCTAssertTrue(files.fileExists(atPath: target.path))
        XCTAssertThrowsError(try IrodoriV5Decoder.fastANE.verifiedGraph(in: folder))
    }

    func testRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["IRODORI_DECODER_FILES"] else { throw XCTSkip("Requires staged decoder files") }
        let source = URL(fileURLWithPath: root)
        let store = IrodoriV5ModelStore(directory: folder)
        let model = folder.appendingPathComponent("Models-INT8")
        try files.createDirectory(at: model, withIntermediateDirectories: true)
        let task = Task {
            try await store.installDecoder(.fastANE, fromDirectory: source) { progress in
                if progress.receivedBytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await task.value; XCTFail("Expected cancellation") } catch is CancellationError {}
        XCTAssertNil(store.installedDecoder(.fastANE))
        XCTAssertGreaterThan(store.partialDecoderBytes(.fastANE) ?? 0, 0)
        if let host = env["IRODORI_DECODER_MIRROR"], let url = URL(string: host) {
            try await store.installDecoder(.fastANE, from: .init(resolveRoot: url))
        } else {
            try await store.installDecoder(.fastANE, fromDirectory: source)
        }
        XCTAssertNotNil(store.installedDecoder(.fastANE))
        XCTAssertNil(store.partialDecoderBytes(.fastANE))
        let graph = try IrodoriV5Decoder.fastANE.verifiedGraph(in: folder)
        let file = graph.appendingPathComponent("metadata.json")
        var content = try Data(contentsOf: file)
        content[0] ^= 1
        try content.write(to: file, options: .atomic)
        XCTAssertThrowsError(try IrodoriV5Decoder.fastANE.verifiedGraph(in: folder))
        try await store.installDecoder(.fastANE, fromDirectory: source)
        _ = try IrodoriV5Decoder.fastANE.verifiedGraph(in: folder)
        try await store.removeDecoder(.fastANE)
        XCTAssertNil(store.installedDecoder(.fastANE))
        XCTAssertTrue(files.fileExists(atPath: model.path))
    }

    #if arch(arm64)
    @available(iOS 18, macOS 15, *)
    func testSwitchDecoderWithBaseModels() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let root = env["IRODORI_DECODER_FILES"], let mf = env["IRODORI_V5_TEST_MODELS"],
              let pdd = env["IRODORI_V5_TEST_PDD2"] else { throw XCTSkip("Requires both generators and decoders") }
        let store = IrodoriV5ModelStore(directory: folder)
        let source = URL(fileURLWithPath: root)
        try await store.installDecoder(.fastANE, fromDirectory: source)
        for path in [pdd, mf] {
            let engine = IrodoriV5Engine(modelDirectory: URL(fileURLWithPath: path), decoderStore: store)
            for kind in [IrodoriV5Decoder.fastANE, .standard] {
                var request = IrodoriV5Request(text: "今日はいい天気です。")
                request.decoder = kind
                _ = try await engine.preload(request)
                var changed = IrodoriV5Request(text: "そうです、その通りです。")
                changed.decoder = kind
                let result = try await engine.synthesize(changed)
                XCTAssertEqual(result.sampleRate, kind == .standard ? 48_000 : 24_000)
                XCTAssertTrue(result.samples.allSatisfy(\.isFinite))
                XCTAssertTrue(result.samples.contains { abs($0) > 0.01 })
                if kind != .standard { XCTAssertEqual(result.metrics.loadMS, 0) }
            }
            await engine.unload()
        }
    }
    #endif
}
