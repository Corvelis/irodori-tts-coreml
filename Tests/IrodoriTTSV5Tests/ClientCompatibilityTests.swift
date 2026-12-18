import Foundation
import XCTest
import IrodoriTTSV5

@available(iOS 18, macOS 15, *)
final class ClientCompatibilityTests: XCTestCase {
    func testPreviousInitializerReference() async {
        let makeEngine = IrodoriV5Engine.init(modelDirectory:referenceLibrary:useWideDecoder:)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let original = makeEngine(folder, nil, false)
        let current = IrodoriV5Engine(modelDirectory: folder, distillation: nil)
        await original.unload()
        await current.unload()
        XCTAssertEqual(IrodoriV5ModelVariant.int8.localFolder, "Models-INT8")
        XCTAssertEqual(IrodoriV5ModelVariant.fp16.localFolder, "Models")
        XCTAssertEqual(IrodoriV5ModelKind.pdd2.localFolder, "Models-PDD2")
    }

    func testExistingExhaustiveSwitchAndStorageIdentity() throws {
        func oldClient(_ variant: IrodoriV5ModelVariant) -> String {
            switch variant {
            case .int8: return "int8"
            case .fp16: return "fp16"
            }
        }
        XCTAssertEqual(IrodoriV5ModelVariant.allCases.map(oldClient), ["int8", "fp16"])
        let store = IrodoriV5ModelStore(directory: FileManager.default.temporaryDirectory)
        for variant in IrodoriV5ModelVariant.allCases {
            let pack = IrodoriV5ModelKind(variant)
            XCTAssertEqual(store.location(for: variant), store.location(for: pack))
            XCTAssertNotEqual(store.location(for: variant), store.location(for: .pdd2))
            let old = try JSONEncoder().encode(variant)
            XCTAssertEqual(try JSONDecoder().decode(IrodoriV5ModelKind.self, from: old), pack)
        }
    }

    // Compile the public client syntax without performing network requests.
    private func consumer(_ store: IrodoriV5ModelStore, _ source: IrodoriV5ModelSource) async throws {
        _ = try await store.install(_:from:progress:)(.int8, source, { _ in })
        _ = try await store.install(.int8) { _ in }
        _ = try await store.install(.fp16, from: source)
        _ = try await store.install(.pdd2)
        _ = try await store.install(.pdd2, from: nil)
        _ = try await store.install(.pdd2, from: source, reusing: nil) { _ in }
    }
}
