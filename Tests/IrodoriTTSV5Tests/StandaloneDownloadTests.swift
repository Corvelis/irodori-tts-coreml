#if arch(arm64)
import XCTest
@testable import IrodoriTTSV5

final class StandaloneDownloadTests: XCTestCase {
    func testStorageEstimateForExplicitDownloads() throws {
        typealias Capacity = IrodoriV5ModelStore.StorageCapacity
        let capacity = Capacity(available: 3_000_000_000, important: 20_000_000_000)
        XCTAssertEqual(capacity.availableBytes, 3_000_000_000)
        XCTAssertEqual(capacity.downloadBytesAvailable, 20_000_000_000)
        XCTAssertNoThrow(try capacity.check(required: 20_000_000_000))
        XCTAssertThrowsError(try capacity.check(required: 20_000_000_001))
        XCTAssertThrowsError(try Capacity(available: 90, important: 0).check(required: 1))
        XCTAssertThrowsError(try Capacity(available: 10, important: nil).check(required: 11))
        XCTAssertEqual(Capacity(available: 70, important: -1).downloadBytesAvailable, 70)
        XCTAssertNil(Capacity(available: nil, important: nil).downloadBytesAvailable)
        XCTAssertNoThrow(try Capacity(available: nil, important: nil).check(required: 1))
    }

    func testRejectUnpinnedDistribution() throws {
        XCTAssertThrowsError(try V5DistributionManifest.read(Data("{}".utf8), variant: .pdd2))
        XCTAssertThrowsError(try IrodoriV5ModelSource(resolveRoot: URL(string: "http://example.org")!))
        XCTAssertEqual(IrodoriV5ModelKind.pdd2.localFolder, "Models-PDD2")
        XCTAssertNotEqual(IrodoriV5ModelSource.pdd2.resolveRoot, IrodoriV5ModelSource.preview.resolveRoot)
    }

    func testInstallFromLoopback() async throws {
        guard #available(macOS 15, iOS 18, *),
              let value = ProcessInfo.processInfo.environment["IRODORI_TEST_MIRROR"],
              let root = URL(string: value), root.host == "127.0.0.1" else {
            throw XCTSkip("Run Scripts/test_pdd2_download.py with both local distributions")
        }
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = IrodoriV5ModelStore(directory: temp)
        defer { try? fm.removeItem(at: temp) }
        let source = try IrodoriV5ModelSource(resolveRoot: root)
        for fault in ["bad-index", "bad-file"] {
            let bad = try IrodoriV5ModelSource(resolveRoot: root.appendingPathComponent(fault))
            do {
                try await store.install(.pdd2, from: bad)
                XCTFail("Accepted invalid model")
            } catch IrodoriV5DownloadError.invalidManifest where fault == "bad-index" {
            } catch IrodoriV5DownloadError.corruptFile(_) where fault == "bad-file" {}
            XCTAssertNil(store.installed(.pdd2))
        }
        try await store.discardPartial(.pdd2)
        let first = try await store.install(.pdd2, from: source) { p in
            XCTAssertEqual(p.localBytes, 0)
        }
        XCTAssertEqual(first.downloadBytes, 1_458_689_467)
        XCTAssertEqual(try IrodoriV5ModelBundle.kind(at: first.directory), .pdd2)
        XCTAssertThrowsError(try IrodoriV5ModelBundle.variant(at: first.directory))
        try await store.remove(.pdd2)
        let mf: IrodoriV5InstalledModel = try await store.install(.int8, from: source)
        XCTAssertEqual(store.installed(.mfInt8)?.directory, mf.directory)
        XCTAssertEqual(mf.variant, .int8)
        let interrupted = Task {
            try await store.install(.pdd2, from: source) { p in
                XCTAssertEqual(p.transferBytes, 940_078_753)
                if p.receivedBytes > p.localBytes && !p.file.isEmpty {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        do {
            _ = try await interrupted.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {}
        XCTAssertGreaterThan(store.partialBytes(for: .pdd2), 0)
        XCTAssertNil(store.installed(.pdd2))
        let resumed = try await store.install(.pdd2, from: source) { p in
            XCTAssertLessThan(p.transferBytes, 940_078_753)
        }
        func inode(_ url: URL) throws -> NSNumber {
            let file = url.appendingPathComponent("text-embeddings.f2")
            return try XCTUnwrap(fm.attributesOfItem(atPath: file.path)[.systemFileNumber] as? NSNumber)
        }
        XCTAssertEqual(try inode(mf.directory), try inode(resumed.directory))
        try await store.remove(.pdd2)
        XCTAssertNotNil(store.installed(.int8))
        // A same-size local file with different content must be fetched again.
        let key = "dacvae_encode_stats.mlmodelc/metadata.json"
        let file = mf.directory.appendingPathComponent(key)
        let correct = try Data(contentsOf: file)
        try Data(repeating: 0, count: correct.count).write(to: file, options: .atomic)
        let pack = try await store.install(.pdd2, from: source, reusing: mf.directory) { p in
            XCTAssertEqual(p.localBytes, 518_610_714 - UInt64(correct.count))
        }
        XCTAssertEqual(try Data(contentsOf: pack.directory.appendingPathComponent(key)), correct)
        try await store.remove(.int8)
        XCTAssertNil(store.installed(.int8))
        XCTAssertNotNil(store.installed(.pdd2))
        let config = try XCTUnwrap(IrodoriV5Distillation.standalonePDD2(at: pack.directory, compactMemory: true))
        let engine = IrodoriV5Engine(modelDirectory: pack.directory, distillation: config)
        let request = IrodoriV5Request(text: "今日はいい天気です。")
        _ = try await engine.preloadFirstSegment(request) { _ in }
        let output = try await engine.synthesize(request)
        XCTAssertEqual(output.metrics.loadMS, 0)
        XCTAssertGreaterThan(output.samples.count, 0)
        let next = try await engine.synthesize(.init(text: "そうです、その通りです。"))
        XCTAssertEqual(next.metrics.loadMS, 0)
        await engine.unload()
        try await store.remove(.pdd2)
        XCTAssertNil(store.installed(.pdd2))
    }
}
#endif
