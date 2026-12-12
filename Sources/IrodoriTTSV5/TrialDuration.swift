#if arch(arm64)
import Accelerate
import Foundation

@available(iOS 18.0, *)
struct TrialDuration {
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
            for _ in 0..<Self.blocks {
                let norm = next(width)
                let speakerProjection = next(modulation * Self.speakerWidth)
                let speakerBias = next(modulation)
                let styleProjection = next(modulation * Self.textWidth)
                let mlpGate = next(width * width)
                let mlpValue = next(width * width)
                let mlpOutput = next(width * width)
                var condition = Self.linear(speakerInput, rows: 1, inputWidth: Self.speakerWidth, outputWidth: modulation,
                                            weights: speakerProjection, bias: speakerBias)
                if let styleInput {
                    let extra = Self.linear(styleInput, rows: 1, inputWidth: Self.textWidth, outputWidth: modulation,
                                            weights: styleProjection)
                    for index in condition.indices { condition[index] += extra[index] }
                }
                let gate = (0..<width).map { tanhf(condition[2 * width + $0]) }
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
