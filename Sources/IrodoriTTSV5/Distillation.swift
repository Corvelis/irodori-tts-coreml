import Foundation

/// Optional, local DeNA model extensions. The standard MF bundle remains independent.
public struct IrodoriV5Distillation: Sendable, Equatable {
    public enum Generator: String, CaseIterable, Sendable {
        case mf = "MF", pdd2 = "PDD2", pdd4 = "PDD4"
        public var steps: Int { self == .pdd2 ? 2 : 4 }

        var schedule: [Float] {
            guard self != .mf else { return [1, 0.75, 0.5, 0.25, 0] }
            return (0..<steps).map { Float(cos(Double($0) * .pi / Double(2 * steps))) } + [0]
        }
    }

    public enum Decoder: String, CaseIterable, Sendable {
        case original, w768, w384
        var filename: String { "wave" + rawValue.dropFirst() }
    }

    public let directory: URL
    public let generator: Generator
    public let decoder: Decoder
    public let accelerated: Bool
    public let fastText: Bool
    /// Keep one text encoder, two DiT shapes and two phase decoder widths resident after preload.
    public let compactMemory: Bool
    public let standalone: Bool

    /// A self-contained PDD2 / w384 bundle does not require a separate MF installation.
    public static func standalonePDD2(at root: URL, compactMemory: Bool = true) -> Self? {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("text-speed.mlmodelc").path),
              let manifest = try? TrialModelManifest.load(from: root, standalonePDD2: true),
              manifest.pddSteps == 2, manifest.isINT8 else { return nil }
        let value = Self(standaloneDirectory: root, compactMemory: compactMemory)
        return value.isInstalled ? value : nil
    }

    private init(standaloneDirectory root: URL, compactMemory: Bool) {
        directory = root
        generator = .pdd2
        decoder = .w384
        accelerated = true
        fastText = true
        standalone = true
        self.compactMemory = compactMemory
    }


    public static func hasFastText(in directory: URL) -> Bool {
        let graph = directory.appendingPathComponent("PDD2/text-speed.mlmodelc")
        return ["coremldata.bin", "model.mil", "weights/weight.bin"].allSatisfy {
            FileManager.default.fileExists(atPath: graph.appendingPathComponent($0).path)
        }
    }

    /// A flexible-width FP16 graph using the same w384 weight blob.
    public var flexibleDecoder: URL? {
        guard decoder == .w384 else { return nil }
        let url = directory.appendingPathComponent("exact384.mlmodelc", isDirectory: true)
        return ["model.mil", "coremldata.bin"].allSatisfy {
            FileManager.default.fileExists(atPath: url.appendingPathComponent($0).path)
        } ? url : nil
    }

    public init(directory: URL, generator: Generator, decoder: Decoder, accelerated: Bool = false,
                fastText: Bool = false, compactMemory: Bool = false) {
        self.standalone = false
        self.compactMemory = compactMemory && generator == .pdd2 && decoder == .w384 && accelerated
        self.directory = directory
        self.generator = generator
        self.decoder = decoder
        self.accelerated = accelerated && decoder == .w384
        self.fastText = fastText && self.accelerated && generator == .pdd2 && Self.hasFastText(in: directory)
    }

    public var generatorDirectory: URL? {
        if standalone { return directory }
        return generator == .mf ? nil : directory.appendingPathComponent(generator.rawValue, isDirectory: true)
    }

    public var decoderDirectory: URL? {
        decoder == .original ? nil : directory.appendingPathComponent(decoder.filename + ".mlmodelc", isDirectory: true)
    }

    /// Check the extension without loading any Core ML models.
    public var isInstalled: Bool {
        func exists(_ root: URL, _ name: String) -> Bool {
            FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path)
        }
        func compiled(_ root: URL) -> Bool {
            ["coremldata.bin", "model.mil", "weights/weight.bin"].allSatisfy { exists(root, $0) }
        }
        if let d = decoderDirectory, !compiled(d) { return false }
        guard let g = generatorDirectory else { return true }
        guard let data = try? Data(contentsOf: g.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(TrialModelManifest.self, from: data),
              manifest.pddSteps == generator.steps, manifest.isINT8, exists(g, "step-tables.f2") else { return false }
        return ["dit", standalone ? "text-speed" : "text-condition", "speaker-condition", "style-condition"].allSatisfy {
            compiled(g.appendingPathComponent($0 + ".mlmodelc"))
        } && ["dit-f128k256", "dit-f256k256"].allSatisfy {
            exists(g, $0 + ".mlmodelc/coremldata.bin") && exists(g, $0 + ".mlmodelc/model.mil")
        }
    }
}
