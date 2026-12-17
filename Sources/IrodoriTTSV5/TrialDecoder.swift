#if arch(arm64)
import CoreML
import Foundation

@available(iOS 18.0, *)
private struct DecoderSignal {
    let width: Int
    let channels: Int
    // The ANE decoder takes and returns Float16. Narrow the CPU output once,
    // then copy overlapping windows without round-tripping through Float32.
    var data: [Float16]

    init(width: Int, channels: Int) {
        self.width = width
        self.channels = channels
        data = Array(repeating: 0, count: width * channels)
    }

    mutating func copy(from output: MLMultiArray, crop: Int, length: Int, offset: Int) throws {
        let shape = output.shape.map(\.intValue)
        guard shape.count >= 3, shape[0] == 1, shape[1] == channels,
              let last = shape.last, crop + length <= last, offset + length <= width else {
            throw IrodoriV5Error.model("DACVAE の出力サイズが一致しません。")
        }
        let strides = output.strides.map(\.intValue)
        let channelStride = strides[1]
        let sampleStride = strides[strides.count - 1]
        let dataWidth = width
        let dataChannels = channels
        try data.withUnsafeMutableBufferPointer { buffer in
            let target = buffer.baseAddress!
            switch output.dataType {
            case .float32:
                let input = output.dataPointer.assumingMemoryBound(to: Float.self)
                for channel in 0..<dataChannels {
                    let row = target + channel * dataWidth + offset
                    let source = input + channel * channelStride + crop * sampleStride
                    for position in 0..<length {
                        row[position] = Float16(source[position * sampleStride])
                    }
                }
            case .float16:
                let input = output.dataPointer.assumingMemoryBound(to: Float16.self)
                for channel in 0..<dataChannels {
                    let row = target + channel * dataWidth + offset
                    let source = input + channel * channelStride + crop * sampleStride
                    if sampleStride == 1 {
                        memcpy(row, source, length * MemoryLayout<Float16>.stride)
                    } else {
                        for position in 0..<length { row[position] = source[position * sampleStride] }
                    }
                }
            default:
                throw IrodoriV5Error.model("DACVAE の出力型が一致しません。")
            }
        }
    }
}

@available(iOS 18.0, *)
struct TrialDecoder {
    let models: TrialModels
    var conversation = false
    var useWideDecoder = false

    // Each new ANE function can cost seconds to load. Reuse two overlapping
    // window sizes in conversation, including for the warm-up utterance.
    private func firstStage(frames: Int) throws -> (MLModel, Int) {
        let widths = models.manifest.stage1Widths
        let limit: Int
        if conversation {
            limit = frames < 24 ? 13 : 24
        } else if models.manifest.isINT8 {
            let compact = frames >= 28 ? 28 : (frames >= 24 ? 24 : 13)
            #if os(iOS) && !targetEnvironment(macCatalyst)
            // A 114-frame utterance takes two f64 calls instead of six f28
            // calls. Keep the original context and never pad a short clip.
            limit = useWideDecoder && frames >= 64 && widths.contains(64) ? 64 : compact
            #else
            limit = compact
            #endif
        } else {
            limit = frames
        }
        guard let width = widths.last(where: { $0 <= limit }) ?? widths.first(where: { $0 <= frames }) else {
            throw IrodoriV5Error.model("音声デコーダーの幅が見つかりません。")
        }
        let model = try models.model("decoder-stage1", units: .cpuAndNeuralEngine, function: "f\(width)", slot: "decoder1")
        return (model, width)
    }

    private func secondStage(frames: Int) throws -> (MLModel, Int) {
        let width: Int
        if conversation { width = frames < 24 ? 128 : 256 }
        else if frames == 28 || (models.manifest.isINT8 && frames > 28) { width = 336 }
        else if frames * 12 >= 768 { width = 768 }
        else if frames * 12 >= 256 { width = 256 }
        else { width = 128 }
        let model = try models.model("decoder_stage_2_2d_fixed_w\(width)", units: .cpuAndNeuralEngine, slot: "decoder2")
        return (model, width)
    }

    func prepareConversationWindows() throws {
        for frames in [13, 24] {
            try Task.checkCancellation()
            _ = try firstStage(frames: frames)
            _ = try secondStage(frames: frames)
        }
    }

    func render(_ latent: [Float], progress: (@Sendable (IrodoriV5PreloadStage) -> Void)? = nil) throws -> [Float] {
        let frames = latent.count / 32
        try Task.checkCancellation()
        progress?(.decoder(0))
        let first = try autoreleasepool {
            let model = try models.model("decoder_stage_0", units: .cpuOnly, slot: "decoder0")
            let input = try floatArray([1, frames, 32], values: latent)
            let prediction = try model.prediction(from: trialProvider(["latent": input]))
            var signal = DecoderSignal(width: frames, channels: 1536)
            try signal.copy(from: trialOutput(prediction, name: "out_0"), crop: 0, length: frames, offset: 0)
            return signal
        }
        try Task.checkCancellation()
        progress?(.decoder(1))
        let (model1, width1) = try firstStage(frames: frames)
        let stage1 = try decode(first, with: model1, width: width1, halo: 5, scale: 12, outputChannels: 768)
        try Task.checkCancellation()
        progress?(.decoder(2))
        let (model2, width2) = try secondStage(frames: frames)
        let stage2 = try decode(stage1, with: model2, width: width2, halo: 5, scale: 10, outputChannels: 384)
        try Task.checkCancellation()
        progress?(.decoder(3))
        let width3 = !conversation && frames == 28 ? 3360 : 1536
        let model3 = try models.model("decoder_stage_3_2d_fixed_w\(width3)", units: .cpuAndNeuralEngine, slot: "decoder3")
        return try decode(stage2, with: model3, width: width3, halo: 10, scale: 16, outputChannels: 1).data.map(Float.init)
    }

    private func decode(_ source: DecoderSignal, with model: MLModel, width: Int, halo: Int,
                        scale: Int, outputChannels: Int) throws -> DecoderSignal {
        guard width <= source.width, width > halo * 2,
              let dtype = model.modelDescription.inputDescriptionsByName["stage_input"]?.multiArrayConstraint?.dataType,
              dtype == .float16 else {
            throw IrodoriV5Error.model("DACVAE の入力サイズが一致しません。")
        }
        var (model, width) = (model, width)
        var input = try trialArray([1, source.channels, 1, width], dtype)
        var provider = try trialProvider(["stage_input": input])
        var output = DecoderSignal(width: source.width * scale, channels: outputChannels)
        var start = 0
        while start < source.width {
            try Task.checkCancellation()
            // Reuse a previously loaded 28-frame window for a short tail.
            // The final window still ends at the true edge with full left context.
            if width == 64, scale == 12, useWideDecoder, start > 0,
               source.width - start + halo <= 28, let small = models.cachedShortDecoder {
                width = 28
                model = small
                input = try trialArray([1, source.channels, 1, width], dtype)
                provider = try trialProvider(["stage_input": input])
            }
            let left = max(0, min(start - halo, source.width - width))
            // Only internal edges need context. Consume the final window once.
            let right = left + width
            let end = right == source.width ? right : right - halo
            let crop = (start - left) * scale
            let count = (end - start) * scale
            try autoreleasepool {
                source.data.withUnsafeBufferPointer { buffer in
                    let inputData = buffer.baseAddress!
                    let destination = input.dataPointer.assumingMemoryBound(to: Float16.self)
                    for channel in 0..<source.channels {
                        memcpy(destination + channel * width, inputData + channel * source.width + left,
                               width * MemoryLayout<Float16>.stride)
                    }
                }
                let prediction = try model.prediction(from: provider)
                try output.copy(from: trialOutput(prediction, name: "stage_output"), crop: crop,
                                length: count, offset: start * scale)
            }
            start = end
        }
        return output
    }
}
#endif
