import AVFoundation
import Foundation

public struct IrodoriV5Reference: Identifiable, Codable, Sendable, Equatable {
    public enum Origin: String, Codable, Sendable { case imported, generated }

    public let id: UUID
    public let title: String
    public let origin: Origin
    public let createdAt: Date
    public let samples: Int
    public let seed: UInt32?
    public let style: String?

    public var seconds: Double { Double(samples) / Double(IrodoriV5Audio.sampleRate) }
}

public struct IrodoriV5ReferenceLibrary: Sendable {
    let root: URL

    public init(root: URL) { self.root = root }

    public func list() throws -> [IrodoriV5Reference] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: root.path) else { return [] }
        return try manager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .compactMap { directory in
                let metadata = directory.appendingPathComponent("reference.json")
                guard let data = try? Data(contentsOf: metadata),
                      let item = try? JSONDecoder().decode(IrodoriV5Reference.self, from: data),
                      item.id.uuidString == directory.lastPathComponent,
                      manager.fileExists(atPath: directory.appendingPathComponent("reference.wav").path) else { return nil }
                return item
            }
            .sorted { $0.createdAt > $1.createdAt }
    }

    public func url(for reference: IrodoriV5Reference) -> URL {
        root.appendingPathComponent(reference.id.uuidString).appendingPathComponent("reference.wav")
    }

    func add(samples: [Float], title: String, origin: IrodoriV5Reference.Origin, seed: UInt32?, style: String?) throws -> IrodoriV5Reference {
        let cleaned = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        let reference = IrodoriV5Reference(id: UUID(), title: cleaned.isEmpty ? "参照音声" : cleaned,
                                       origin: origin, createdAt: Date(), samples: samples.count, seed: seed, style: style)
        let manager = FileManager.default
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".\(reference.id.uuidString)")
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: staging) }
        try IrodoriV5Audio.writeWAV(samples, at: staging.appendingPathComponent("reference.wav"))
        try JSONEncoder().encode(reference).write(to: staging.appendingPathComponent("reference.json"), options: .atomic)
        try manager.moveItem(at: staging, to: url(for: reference).deletingLastPathComponent())
        return reference
    }

    func remove(_ reference: IrodoriV5Reference) throws {
        try FileManager.default.removeItem(at: url(for: reference).deletingLastPathComponent())
    }
}

public enum IrodoriV5Audio {
    public static let sampleRate = 48_000
    public static let referenceLimitSeconds = 30

    struct ReadAudio {
        let samples: [Float]
        let clipped: Bool
    }

    static func readReference(_ url: URL) throws -> ReadAudio {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = format.sampleRate
        guard rate.isFinite, (8_000...384_000).contains(rate), file.length > 0,
              let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw IrodoriV5Error.input("音声ファイルを読み込めません。WAV、M4A または MP3 を選んでください。")
        }
        let limit = AVAudioFramePosition(rate * Double(referenceLimitSeconds))
        let sourceFrames = AVAudioFrameCount(min(file.length, limit))
        let clipped = file.length > limit
        let blockSize = min(sourceFrames, 32_768)
        guard let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: blockSize),
              let monoInput = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: sourceFrames) else {
            throw IrodoriV5Error.input("音声を読み込むためのバッファーが不足しています。")
        }
        guard let source = input.floatChannelData, let destination = monoInput.floatChannelData?[0] else {
            throw IrodoriV5Error.input("この音声のチャンネルを読み取れません。")
        }
        let channels = Int(format.channelCount)
        var filled: AVAudioFrameCount = 0
        while filled < sourceFrames {
            try file.read(into: input, frameCount: min(blockSize, sourceFrames - filled))
            guard input.frameLength > 0 else { break }
            for frame in 0..<Int(input.frameLength) {
                var sum: Float = 0
                for channel in 0..<channels { sum += source[channel][frame] }
                destination[Int(filled) + frame] = sum / Float(channels)
            }
            filled += input.frameLength
        }
        monoInput.frameLength = filled
        if rate == Double(sampleRate) {
            let samples = Array(UnsafeBufferPointer(start: destination, count: Int(monoInput.frameLength)))
            try validateReference(samples)
            return ReadAudio(samples: samples, clipped: clipped)
        }
        guard let target = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1),
              let converter = AVAudioConverter(from: mono, to: target),
              let resampled = AVAudioPCMBuffer(pcmFormat: target,
                frameCapacity: AVAudioFrameCount(ceil(Double(monoInput.frameLength) * Double(sampleRate) / rate)) + 512) else {
            throw IrodoriV5Error.input("参照音声を48 kHzに変換できません。")
        }
        var sent = false
        var conversionError: NSError?
        let status = converter.convert(to: resampled, error: &conversionError) { _, output in
            if sent { output.pointee = .endOfStream; return nil }
            sent = true
            output.pointee = .haveData
            return monoInput
        }
        guard status != .error, let data = resampled.floatChannelData?[0] else {
            throw conversionError ?? IrodoriV5Error.input("参照音声の変換に失敗しました。") as NSError
        }
        let count = min(Int(resampled.frameLength), referenceLimitSeconds * sampleRate)
        let samples = Array(UnsafeBufferPointer(start: data, count: count))
        try validateReference(samples)
        return ReadAudio(samples: samples, clipped: clipped)
    }

    static func validateReference(_ samples: [Float]) throws {
        guard (sampleRate / 2 ... sampleRate * referenceLimitSeconds).contains(samples.count),
              samples.allSatisfy(\.isFinite), samples.contains(where: { abs($0) > 0.0001 }) else {
            throw IrodoriV5Error.input("声が入った0.5〜30秒の参照音声を選んでください。")
        }
    }

    static func writeWAV(_ samples: [Float], at url: URL, sampleRate: Int = IrodoriV5Audio.sampleRate) throws {
        guard !samples.isEmpty, samples.count <= (Int(UInt32.max) - 36) / 2, samples.allSatisfy(\.isFinite) else {
            throw IrodoriV5Error.input("書き出せる音声がありません。")
        }
        var bytes = Data(capacity: 44 + samples.count * 2)
        func header<T: FixedWidthInteger>(_ number: T) {
            var little = number.littleEndian
            withUnsafeBytes(of: &little) { bytes.append(contentsOf: $0) }
        }
        let count = UInt32(samples.count * 2)
        bytes.append(contentsOf: "RIFF".utf8)
        header(count + 36)
        bytes.append(contentsOf: "WAVEfmt ".utf8)
        header(UInt32(16))
        header(UInt16(1))
        header(UInt16(1))
        header(UInt32(sampleRate))
        header(UInt32(sampleRate * 2))
        header(UInt16(2))
        header(UInt16(16))
        bytes.append(contentsOf: "data".utf8)
        header(count)
        bytes.append(pcm16(samples))
        try bytes.write(to: url, options: .atomic)
    }

    static func pcm16(_ samples: [Float], trimLeadingSilence: Bool = false) -> Data {
        // Leave 60 ms before even a quiet consonant or breath. Keep all pauses
        // between chunks and never shorten an entirely quiet recording.
        var start = 0
        if trimLeadingSilence, let onset = samples.firstIndex(where: { abs($0) >= 0.001 }) {
            start = min(sampleRate / 5, max(0, onset - sampleRate * 60 / 1000))
        }
        var pcm = Data(count: (samples.count - start) * MemoryLayout<Int16>.stride)
        pcm.withUnsafeMutableBytes { bytes in
            let values = bytes.bindMemory(to: Int16.self)
            for index in values.indices {
                values[index] = Int16((max(-1, min(1, samples[start + index])) * 32_767).rounded()).littleEndian
            }
        }
        return pcm
    }
}
