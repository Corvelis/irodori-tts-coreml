import Foundation

extension IrodoriV5Distillation {
    /// Assemble a self-contained model from existing read-only files on the same volume.
    /// All links are regular file hard links. Removing an original never invalidates the pack.
    public static func stageStandalonePDD2(base: URL, extensionRoot: URL, destination: URL) throws {
        let fm = FileManager.default
        let pdd = extensionRoot.appendingPathComponent("PDD2")
        let parent = destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".pdd2-\(UUID().uuidString)", isDirectory: true)
        guard !fm.fileExists(atPath: destination.path) else { throw CocoaError(.fileWriteFileExists) }
        guard try IrodoriV5ModelBundle.variant(at: base) == .int8 else { throw IrodoriV5Error.missingModels }
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }

        func link(_ file: URL, to target: URL, shareWeights: Bool) throws {
            try Task.checkCancellation()
            let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
            guard values.isSymbolicLink != true else { throw CocoaError(.fileReadUnsupportedScheme) }
            if values.isDirectory == true {
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
                for item in try fm.contentsOfDirectory(at: file, includingPropertiesForKeys: nil) {
                    if shareWeights && item.lastPathComponent == "weight.bin" && file.lastPathComponent == "weights" { continue }
                    try link(item, to: target.appendingPathComponent(item.lastPathComponent), shareWeights: shareWeights)
                }
            } else {
                guard values.isRegularFile == true else { throw CocoaError(.fileReadUnknown) }
                try fm.linkItem(at: file, to: target)
            }
        }
        func add(_ root: URL, _ path: String, shared: Bool = false) throws {
            try link(root.appendingPathComponent(path), to: staging.appendingPathComponent(path), shareWeights: shared)
        }
        for path in ["tokenizer.json", "text-embeddings.f2", "style-embeddings.f2",
                     "duration-weights.f32", "dacvae_encode_stats.mlmodelc"] {
            try add(base, path)
        }
        for path in ["manifest.json", "step-tables.f2", "dit.mlmodelc", "text-speed.mlmodelc",
                     "duration-speed.mlmodelc", "style-condition.mlmodelc", "speaker-condition.mlmodelc"] {
            try add(pdd, path)
        }
        for path in ["dit-f64k96.mlmodelc", "dit-f128k256.mlmodelc", "dit-f256k256.mlmodelc"] {
            try add(pdd, path, shared: true)
        }
        try add(extensionRoot, "wave384.mlmodelc")
        try add(extensionRoot, "exact384.mlmodelc", shared: true)
        for width in [32, 48, 56, 64, 80, 120] {
            try add(extensionRoot, "PhasePads/pad384f\(width).mlmodelc", shared: width != 48)
        }
        for name in try fm.contentsOfDirectory(atPath: extensionRoot.path)
            where name == "NOTICE.txt" || name.hasSuffix("LICENSE.txt") {
            try add(extensionRoot, name)
        }
        guard standalonePDD2(at: staging) != nil else { throw IrodoriV5Error.missingModels }
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: destination)
    }
}
