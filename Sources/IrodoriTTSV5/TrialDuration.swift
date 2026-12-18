#if arch(arm64)
import Accelerate
import CoreML
import Foundation

@available(iOS 18.0, *)
final class TrialDuration {
    // Owned by one serial synthesis session. A sentence change does not
    // change the speaker/style projections used in the three MLP blocks.
    private struct Modulation {
        let condition: [Float]
        let gate: [Float]
    }
    private var cached: (speaker: [Float]?, style: [Float]?, layers: [Modulation])?

    private var acceleration: MLModel?
    private var conditionArray: MLMultiArray?
    private var input: MLMultiArray?
    private var previousCount = 0

    func install(_ model: MLModel) {
        acceleration = model
        conditionArray = nil
    }

    private func scores(_ text: [Float], tokens: Int, model: MLModel, layers: [Modulation]) throws -> Float {
        if conditionArray == nil {
            let c = try trialArray([1, 9216, 1, 1])
            let p = c.dataPointer.assumingMemoryBound(to: Float16.self)
            for (b, block) in layers.enumerated() {
                for i in 0..<1024 {
                    p[3072*b+i] = Float16(block.condition[i])
                    p[3072*b+1024+i] = Float16(1 + block.condition[1024+i])
                    p[3072*b+2048+i] = Float16(block.gate[i])
                }
            }
            conditionArray = c
        }
        if input == nil {
            let x = try trialArray([1, 64, 512])
            memset(x.dataPointer, 0, x.count * 2)
            input = x
        }
        let x = input!
        let data = x.dataPointer.assumingMemoryBound(to: Float16.self)
        for i in text.indices { data[i] = Float16(text[i]) }
        if previousCount > text.count {
            memset(data + text.count, 0, (previousCount - text.count) * 2)
        }
        previousCount = text.count
        let output = try model.prediction(from: trialProvider(["x": x, "c": conditionArray!]))
        let a = try trialOutput(output, name: "scores")
        guard a.dataType == .float16, a.count == 64, let stride = a.strides.last?.intValue else {
            throw IrodoriV5Error.model("発話長の出力形式が一致しません。")
        }
        let p = a.dataPointer.assumingMemoryBound(to: Float16.self)
        var frames: Float = 0
        for i in 0..<tokens {
            let x = Float(p[i * stride])
            frames += max(0, x) + log1pf(expf(-abs(x)))
        }
        return frames
    }

    private static let width = 1024
    private static let textWidth = 512
    private static let speakerWidth = 768
    private static let blocks = 3
    private let weights: Data

    init(url: URL) throws {
        weights = try Data(contentsOf: url, options: .alwaysMapped)
        let width = Self.width
        let modulation = 3 * width
        let blockWeights = width + modulation * Self.speakerWidth + modulation + modulation * Self.textWidth + 3 * width * width
        let count = Self.speakerWidth + width * Self.textWidth + width + Self.blocks * blockWeights + 2 * width + 1
        guard weights.count == count * MemoryLayout<Float>.stride else {
            throw IrodoriV5Error.model("長さ予測の重みが一致しません。")
        }
    }

    func predict(text: TrialCondition, speaker: TrialCondition?, style: TrialCondition?) throws -> Float {
        guard text.state.count == text.tokens * Self.textWidth,
              speaker.map({ $0.state.count == Self.speakerWidth }) ?? true,
              style.map({ $0.state.count == $0.tokens * Self.textWidth }) ?? true else {
            throw IrodoriV5Error.model("長さ予測の条件を読み取れませんでした。")
        }
        let styleState = style.map { condition in
            return (0..<Self.textWidth).map { column in
                var sum: Float = 0
                for row in 0..<condition.tokens { sum += condition.state[row * Self.textWidth + column] }
                return sum / Float(condition.tokens)
            }
        }
        if let model = acceleration, let cache = cached, text.tokens <= 64,
           cache.speaker == speaker?.state, cache.style == styleState {
            try Task.checkCancellation()
            if let predicted = try? scores(text.state, tokens: text.tokens, model: model, layers: cache.layers),
               predicted.isFinite, predicted > 0 {
                // Use FP32 for predictions close to a frame boundary.
                if abs(predicted - predicted.rounded(.toNearestOrEven)) < 0.45 {
                    return predicted
                }
            }
        }
        return rawPrediction(text: text.state, tokens: text.tokens, speaker: speaker?.state, style: styleState)
    }

    func rawPrediction(text: [Float], tokens: Int, speaker: [Float]?, style: [Float]?) -> Float {
        let width = Self.width
        let modulation = 3 * width
        return weights.withUnsafeBytes { buffer in
            var cursor = buffer.bindMemory(to: Float.self).baseAddress!
            func next(_ count: Int) -> UnsafePointer<Float> {
                let address = cursor
                cursor += count
                return address
            }
            let nullSpeaker = next(Self.speakerWidth)
            let speakerInput = (speaker ?? Array(UnsafeBufferPointer(start: nullSpeaker, count: Self.speakerWidth))).map(Self.silu)
            let styleInput = style?.map(Self.silu)
            let inputProjection = next(width * Self.textWidth)
            let inputBias = next(width)
            var hidden = Self.linear(text, rows: tokens, inputWidth: Self.textWidth, outputWidth: width,
                                     weights: inputProjection, bias: inputBias)
            let reuse = cached != nil && cached?.speaker == speaker && cached?.style == style
            var layers = reuse ? (cached?.layers ?? []) : []
            for block in 0..<Self.blocks {
                let norm = next(width)
                let speakerProjection = next(modulation * Self.speakerWidth)
                let speakerBias = next(modulation)
                let styleProjection = next(modulation * Self.textWidth)
                let mlpGate = next(width * width)
                let mlpValue = next(width * width)
                let mlpOutput = next(width * width)
                if !reuse {
                    var condition = Self.linear(speakerInput, rows: 1, inputWidth: Self.speakerWidth, outputWidth: modulation,
                                                weights: speakerProjection, bias: speakerBias)
                    if let styleInput {
                        let extra = Self.linear(styleInput, rows: 1, inputWidth: Self.textWidth, outputWidth: modulation,
                                                weights: styleProjection)
                        for index in condition.indices { condition[index] += extra[index] }
                    }
                    let gate = (0..<width).map { tanhf(condition[2 * width + $0]) }
                    layers.append(Modulation(condition: condition, gate: gate))
                }
                let condition = layers[block].condition
                let gate = layers[block].gate
                var normalized = hidden
                Self.normalize(&normalized, rows: tokens, width: width, weights: norm)
                for index in normalized.indices {
                    let column = index % width
                    normalized[index] = normalized[index] * (1 + condition[width + column]) + condition[column]
                }
                var mlp = Self.linear(normalized, rows: tokens, inputWidth: width, outputWidth: width, weights: mlpGate)
                let value = Self.linear(normalized, rows: tokens, inputWidth: width, outputWidth: width, weights: mlpValue)
                for index in mlp.indices { mlp[index] = Self.silu(mlp[index]) * value[index] }
                let residual = Self.linear(mlp, rows: tokens, inputWidth: width, outputWidth: width, weights: mlpOutput)
                for index in hidden.indices { hidden[index] += gate[index % width] * residual[index] }
            }
            if !reuse { conditionArray = nil; cached = (speaker, style, layers) }
            Self.normalize(&hidden, rows: tokens, width: width, weights: next(width))
            let projection = next(width)
            let bias = next(1)
            let result = Self.linear(hidden, rows: tokens, inputWidth: width, outputWidth: 1, weights: projection, bias: bias)
            return result.reduce(0) { $0 + max(0, $1) + log1pf(expf(-abs($1))) }
        }
    }

    private static func linear(_ input: [Float], rows: Int, inputWidth: Int, outputWidth: Int,
                               weights: UnsafePointer<Float>, bias: UnsafePointer<Float>? = nil) -> [Float] {
        var output = [Float](repeating: 0, count: rows * outputWidth)
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(rows), Int32(outputWidth), Int32(inputWidth), 1,
                    input, Int32(inputWidth), weights, Int32(inputWidth), 0, &output, Int32(outputWidth))
        if let bias {
            for index in output.indices { output[index] += bias[index % outputWidth] }
        }
        return output
    }

    private static func normalize(_ input: inout [Float], rows: Int, width: Int, weights: UnsafePointer<Float>) {
        for row in 0..<rows {
            let start = row * width
            var squares: Float = 0
            for column in 0..<width { squares += input[start + column] * input[start + column] }
            let inverse = 1 / sqrtf(squares / Float(width) + 0.00001)
            for column in 0..<width { input[start + column] *= inverse * weights[column] }
        }
    }

    private static func silu(_ value: Float) -> Float { value / (1 + expf(-value)) }

}
#endif
