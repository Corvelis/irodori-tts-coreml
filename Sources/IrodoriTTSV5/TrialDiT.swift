#if arch(arm64)
import CoreML
import Foundation

private struct TrialRandom {
    var state: UInt64

    mutating func fraction() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var word = state
        word = (word ^ (word >> 30)) &* 0xBF58476D1CE4E5B9
        word = (word ^ (word >> 27)) &* 0x94D049BB133111EB
        word ^= word >> 31
        return (Double(word >> 11) + 0.5) / 9_007_199_254_740_992.0
    }

    mutating func gaussian() -> (Float, Float) {
        let radius = sqrt(-2 * log(fraction()))
        let phase = 2 * Double.pi * fraction()
        return (Float(radius * cos(phase)), Float(radius * sin(phase)))
    }
}

@available(iOS 18.0, *)
final class TrialDiT {
    private let models: TrialModels
    private let schedule: [Float]
    private let outputWidth: Int
    private let stepTables: [MLMultiArray]

    private struct Context {
        var ids: [UUID]
        var tokens: Int
        let k: MLMultiArray
        let v: MLMultiArray
    }
    // Both widths occur in a normal mixed-length conversation. Never discard
    // the narrow allocation just because one response required a wide graph.
    private var packed: [Int: Context] = [:]
    private struct Plan {
        let noise: MLMultiArray
        let mask: MLMultiArray
        let options: MLPredictionOptions
        let feeds: [MLFeatureProvider]
    }
    private var plans: [String: Plan] = [:]
    private var initialNoise: (seed: UInt32, values: [Float])?
    private var rope = [Int: (MLMultiArray, MLMultiArray)]()

    init(models: TrialModels) throws {
        self.models = models
        let mode = models.distillation?.generator ?? .mf
        schedule = mode.schedule
        outputWidth = mode == .mf ? 32 : 32 * mode.steps
        let data = try Data(contentsOf: models.ditDirectory.appendingPathComponent("step-tables.f2"), options: .mappedIfSafe)
        let stepBytes = 12 * 7680 * MemoryLayout<Float16>.stride
        guard data.count == mode.steps * stepBytes else { throw IrodoriV5Error.model("DiT の時刻テーブルが無効です。") }
        stepTables = try (0..<mode.steps).map { step in
            let array = try trialArray([1, 12, 7680])
            data.withUnsafeBytes { source in
                _ = memcpy(array.dataPointer, source.baseAddress! + step * stepBytes, stepBytes)
            }
            return array
        }
    }

    func primeShapes() throws {
        var seen = Set<String>()
        for frames in [64, 128, 256] {
            try Task.checkCancellation()
            try autoreleasepool {
                let (shape, model) = try models.selectDiT(frames: frames, context: 1, preparing: true)
                guard seen.insert(shape.name).inserted else { return }
                let keys = try trialArray([12, 20, shape.context, 64])
                let noise = try trialArray([1, shape.frames, 32])
                let mask = try trialArray([1, 1, 1, shape.context + shape.frames])
                for x in [keys, noise, mask] { memset(x.dataPointer, 0, x.count * 2) }
                let (cosine, sine) = try rotation(shape.frames)
                let feed = try trialProvider(["noise": noise, "keys": keys, "values": keys,
                    "mask_bias": mask, "rope_cos": cosine, "rope_sin": sine, "step_table": stepTables[0]])
                _ = try model.prediction(from: feed)
            }
        }
    }

    func generate(frames: Int, seed: UInt32, conditions: [TrialCondition], preparing: Bool) throws -> [Float] {
        let contextTokens = conditions.reduce(0) { $0 + $1.tokens }
        let (function, model) = try models.selectDiT(frames: frames, context: contextTokens, preparing: preparing)
        let (keys, values) = try context(conditions, width: function.context)
        let plan: Plan
        if let hit = plans[function.name] {
            plan = hit
        } else {
            let noise = try trialArray([1, function.frames, 32])
            let options = MLPredictionOptions()
            options.outputBackings = ["velocity": try trialArray([1, function.frames, outputWidth])]
            let mask = try trialArray([1, 1, 1, function.frames + function.context])
            let (cosArray, sinArray) = try rotation(function.frames)
            let feeds = try stepTables.map { table in
                try trialProvider(["noise": noise, "keys": keys, "values": values,
                    "mask_bias": mask, "rope_cos": cosArray, "rope_sin": sinArray, "step_table": table])
            }
            plan = Plan(noise: noise, mask: mask, options: options, feeds: feeds)
            // Only accelerated sessions keep their per-width K/V arrays.
            if models.distillation?.accelerated == true { plans[function.name] = plan }
        }
        let noise = plan.noise
        let flags = plan.mask.dataPointer.assumingMemoryBound(to: Float16.self)
        flags.update(repeating: -10000, count: plan.mask.count)
        flags.update(repeating: 0, count: frames)
        (flags + function.frames).update(repeating: 0, count: contextTokens)
        // Cache only the deterministic Gaussian prefix, never a generated latent.
        var latent: [Float]
        if let cached = initialNoise, cached.seed == seed, cached.values.count >= frames * 32 {
            latent = Array(cached.values.prefix(frames * 32))
        } else {
            var random = TrialRandom(state: UInt64(seed))
            var values = [Float](repeating: 0, count: max(frames, 256) * 32)
            for i in stride(from: 0, to: values.count, by: 2) {
                (values[i], values[i + 1]) = random.gaussian()
            }
            initialNoise = (seed, values)
            latent = Array(values.prefix(frames * 32))
        }
        let input = noise.dataPointer.assumingMemoryBound(to: Float16.self)
        memset(input, 0, noise.count * 2)
        for (step, features) in plan.feeds.enumerated() {
            let dt = schedule[step + 1] - schedule[step]
            let offset = outputWidth == 32 ? 0 : step * 32
            try Task.checkCancellation()
            for index in latent.indices { input[index] = Float16(latent[index]) }
            try autoreleasepool {
                let output = try model.prediction(from: features, options: plan.options)
                let velocity = try trialOutput(output, name: "velocity")
                guard velocity.dataType == .float16, velocity.shape.map(\.intValue) == [1, function.frames, outputWidth] else {
                    throw IrodoriV5Error.model("DiT の出力サイズが一致しません。")
                }
                let data = velocity.dataPointer.assumingMemoryBound(to: Float16.self)
                let strides = velocity.strides.map(\.intValue)
                for frame in 0..<frames {
                    for channel in 0..<32 {
                        latent[frame * 32 + channel] += Float(data[frame * strides[1] + (offset + channel) * strides[2]]) * dt
                    }
                }
            }
        }
        guard latent.allSatisfy(\.isFinite) else { throw IrodoriV5Error.model("音声生成中に無効な数値が出ました。") }
        return latent
    }

    private func rotation(_ frames: Int) throws -> (MLMultiArray, MLMultiArray) {
        if let saved = rope[frames] { return saved }
        let frequencies = (0..<32).map { powf(10000, -Float($0) / 32) }
        var cosine = [Float16]()
        var sine = [Float16]()
        for frame in 0..<frames {
            for frequency in frequencies {
                let angle = Float(frame) * frequency
                cosine.append(Float16(cosf(angle)))
                sine.append(Float16(sinf(angle)))
            }
        }
        let cosArray = try halfArray([1, 1, frames, 32], values: cosine)
        let sinArray = try halfArray([1, 1, frames, 32], values: sine)

        rope[frames] = (cosArray, sinArray)
        return (cosArray, sinArray)
    }

    // Only stage the conditioning tensors. Generation always verifies their
    // identities and runs the full schedule, even after an interrupted edit.
    func prepareContext(_ conditions: [TrialCondition], width: Int) throws {
        _ = try context(conditions, width: width)
    }

    private func context(_ conditions: [TrialCondition], width: Int) throws -> (MLMultiArray, MLMultiArray) {
        let ids = conditions.map(\.id)
        let n = conditions.reduce(0) { $0 + $1.tokens }
        guard n <= width else { throw IrodoriV5Error.model("音声条件の長さがモデルの上限を超えています。") }
        let k: MLMultiArray, v: MLMultiArray
        if let old = packed[width] {
            if old.ids == ids { return (old.k, old.v) }
            k = old.k
            v = old.v
            if old.tokens > n {
                for array in [k, v] {
                    let ptr = array.dataPointer.assumingMemoryBound(to: Float16.self)
                    for head in 0..<(12 * 20) {
                        memset(ptr + (head * width + n) * 64, 0, (old.tokens - n) * 128)
                    }
                }
            }
        } else {
            k = try trialArray([12, 20, width, 64])
            v = try trialArray([12, 20, width, 64])
            memset(k.dataPointer, 0, k.count * 2)
            memset(v.dataPointer, 0, v.count * 2)
        }
        var offset = 0
        for condition in conditions {
            condition.keys.copy(into: k, width: width, offset: offset)
            condition.values.copy(into: v, width: width, offset: offset)
            offset += condition.tokens
        }
        if models.distillation?.accelerated == true { packed[width] = Context(ids: ids, tokens: n, k: k, v: v) }
        return (k, v)
    }

    static func trimmedFrames(_ latent: [Float]) -> Int {
        let total = latent.count / 32
        let window = 20 * 32
        for frame in 0..<max(0, total - 1) {
            let start = frame * 32
            let stop = min(latent.count, start + window)
            var sum = 0.0
            var squares = 0.0
            for sample in latent[start..<stop] {
                let value = Double(sample)
                sum += value
                squares += value * value
            }
            let mean = sum / Double(window)
            let variance = max(0, (squares - sum * mean) / Double(window - 1))
            if frame > 0 && abs(mean) < 0.1 && variance < 0.05 * 0.05 { return frame }
        }
        return total
    }
}
#endif
