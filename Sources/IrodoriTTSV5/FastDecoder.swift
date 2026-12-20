#if arch(arm64)
import Accelerate
import CoreML
import Foundation

/// Aratako LFM decoder. A session reuses the model, masks and inverse FFT plan.
/// A 25 Hz latent produces 3 spectra with a 320-sample hop (24 kHz).
final class FastDecoder {
    private final class Window {
        let width: Int
        let model: MLModel
        let z: MLMultiArray
        let valid: MLMultiArray
        let features: MLDictionaryFeatureProvider

        init(url: URL, width: Int) throws {
            self.width = width
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndNeuralEngine
            model = try MLModel(contentsOf: url, configuration: config)
            z = try MLMultiArray(shape: [1, NSNumber(value: width), 32], dataType: .float32)
            valid = try MLMultiArray(shape: [1, NSNumber(value: width * 3)], dataType: .float32)
            features = try MLDictionaryFeatureProvider(dictionary: ["latent":z, "valid":valid])
        }

        func prime() throws {
            memset(z.dataPointer, 0, z.count * 4)
            valid.dataPointer.assumingMemoryBound(to: Float.self).update(repeating: 1, count: valid.count)
            _ = try model.prediction(from: features)
        }
    }
    private let regular: Window
    private let short: Window?
    private let fft: vDSP_DFT_Setup
    private let window: [Float]
    // Scratch storage belongs to the serial engine. The real inverse DFT
    // reconstructs the negative frequencies without building a mirrored array.
    private let work: UnsafeMutablePointer<Float>

    init(url: URL) throws {
        regular = try Window(url: url, width: 128)
        if #available(iOS 18, macOS 15, *) {
            // Warm both decoder widths at load time, even when the
            // preload sentence only exercises one of them.
            try regular.prime()
            do {
                let smallURL = url.deletingLastPathComponent().appendingPathComponent("ANE64.mlmodelc")
                let small = try Window(url: smallURL, width: 64)
                try small.prime()
                short = small
            } catch {
                try Task.checkCancellation()
                short = nil
            }
        } else {
            short = nil
        }
        guard let setup = vDSP_DFT_zrop_CreateSetup(nil, 1280, .INVERSE) else {
            throw IrodoriV5Error.model("24 kHzの逆FFTを準備できません。")
        }
        fft = setup
        work = .allocate(capacity: 6 * 672 + 1280)
        window = (0..<1280).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / 1280)) }
    }

    deinit { work.deallocate(); vDSP_DFT_DestroySetup(fft) }

    var hasShortWindow: Bool { short != nil }

    private let reconstruction = DispatchQueue(label: "Irodori.iSTFT", qos: .userInitiated)
    private final class Output {
        var pcm: [Float]
        init(count: Int) { pcm = [Float](repeating: 0, count: count) }
    }

    private func reconstruct(_ spec: MLMultiArray, _ cursor: Int, _ end: Int, _ start: Int, _ output: Output) {
        let base = spec.dataPointer.assumingMemoryBound(to: Float.self)
        let line = spec.strides[1].intValue, stride = spec.strides[2].intValue
        let mag = work, angle = work + 672
        let real = work + 1344, imag = work + 2016
        let even = work + 2688, odd = work + 3360, wave = work + 4032
        var split = DSPSplitComplex(realp: even, imagp: odd)
        var n: Int32 = 641
        var ceil: Float = 8
        output.pcm.withUnsafeMutableBufferPointer { buffer in
            for i in (cursor*3)..<(end*3) {
                let row = base + (i-start*3)*line
                var floor = -Float.greatestFiniteMagnitude
                vDSP_vclip(row, stride, &floor, &ceil, mag, 1, 641)
                let phase = row + 641 * stride
                if stride == 1 { angle.update(from: phase, count: 641) }
                else { for k in 0..<641 { angle[k] = phase[k*stride] } }
                vvexpf(mag, mag, &n)
                vvsincosf(imag, real, angle, &n)
                vDSP_vmul(real, 1, mag, 1, real, 1, 641)
                vDSP_vmul(imag, 1, mag, 1, imag, 1, 640)
                imag[0] = real[640]
                vDSP_DFT_Execute(fft, real, imag, even, odd)
                wave.withMemoryRebound(to: DSPComplex.self, capacity: 640) {
                    vDSP_ztoc(&split, 1, $0, 2, 640)
                }
                let dest = buffer.baseAddress! + i*320
                vDSP_vma(wave, 1, window, 1, dest, 1, dest, 1, 1280)
            }
        }
    }

    func render(_ input: [Float]) throws -> [Float] {
        guard !input.isEmpty, input.count % 32 == 0 else { throw IrodoriV5Error.model("Fast Decoderの入力が不正です。") }
        let frames = input.count / 32
        let plan = frames <= 64 ? (short ?? regular) : regular
        let z = plan.z, valid = plan.valid, width = plan.width
        let output = Output(count: frames * 960 + 960)
        // Always join in-flight work on errors and cancellation before reusing scratch storage.
        var outstanding = false
        defer { if outstanding { reconstruction.sync {} } }
        // 3 symmetric attention layers (30) and 5 short convolutions (3).
        // Keep 37 latent frames of context. Perform overlap-add just once, globally.
        var cursor = 0
        while cursor < frames {
            try Task.checkCancellation()
            let start = max(0, min(cursor - 37, frames - width))
            let length = min(frames, width)
            let end = start + length == frames ? frames : start + width - 37
            try autoreleasepool {
                let ptr = z.dataPointer.assumingMemoryBound(to: Float.self)
                input.withUnsafeBufferPointer { ptr.update(from: $0.baseAddress! + start*32, count: length*32) }
                (ptr + length*32).update(repeating: 0, count: (width-length)*32)
                let mask = valid.dataPointer.assumingMemoryBound(to: Float.self)
                mask.update(repeating: 1, count: length*3)
                (mask + length*3).update(repeating: 0, count: (width-length)*3)
                let prediction = try plan.model.prediction(from: plan.features)
                guard let spec = prediction.featureValue(for: "spectra")?.multiArrayValue,
                      spec.dataType == .float32, spec.shape.map(\.intValue) == [1,width * 3,1282] else {
                    throw IrodoriV5Error.model("Fast Decoderの出力サイズを確認してください。")
                }
                if frames > width {
                    // Retain each prediction until the serial overlap-add finishes.
                    // The next Core ML window can run while this one is decoded.
                    let first = cursor
                    outstanding = true
                    reconstruction.async { [self] in
                        reconstruct(spec, first, end, start, output)
                    }
                } else {
                    reconstruct(spec, cursor, end, start, output)
                }
            }
            cursor = end
        }
        if outstanding {
            reconstruction.sync {}
            outstanding = false
        }
        let audio = output.pcm
        // Four overlapping periodic Hann windows have a constant squared sum of 1.5
        // except at the two ends. The upstream decoder trims half the excess.
        let count = frames*960
        var scale: Float = 0.92 / (1280 * 1.5)
        var pcm = [Float](repeating: 0, count: count)
        audio.withUnsafeBufferPointer { vDSP_vsmul($0.baseAddress! + 480,1,&scale,&pcm,1,vDSP_Length(count)) }
        for i in 0..<480 {
            for index in [i, count-1-i] {
                let at = index+480
                var env: Float = 0
                for j in max(0,at/320-3)...min(frames*3-1,at/320) {
                    let w = window[at-j*320]
                    env += w*w
                }
                pcm[index] *= 1.5 / env
            }
        }
        return pcm
    }
}
#endif
