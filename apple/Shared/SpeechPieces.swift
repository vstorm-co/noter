import Accelerate
import AVFoundation

/// Parts of a recording in which somebody speaks, short enough for a speech model. Silence between them is never sent.
nonisolated struct SpeechPiece: Equatable, Sendable {
    let channel: Int
    let start: TimeInterval
    let end: TimeInterval
}

nonisolated enum SpeechPieces {
    /// Loudness is measured in steps of this many seconds.
    static let step = 0.05
    /// A pause that ends a piece, a shorter one that ends a long piece, and the longest piece.
    private static let (pause, shortPause, long, longest) = (1.2, 0.4, 15.0, 30.0)
    /// The first and last sound of a sentence is quieter than the limit.
    private static let margin = 0.25

    /// `levels` are root mean squares, one for each step.
    static func find(in levels: [Float], channel: Int) -> [SpeechPiece] {
        let limit = speechLimit(levels)
        var pieces: [SpeechPiece] = []
        var (first, last): (Int?, Int) = (nil, 0)
        func close(at end: Int) {
            guard let begin = first else { return }
            let from = max(Double(begin) * step - margin, pieces.last?.end ?? 0)
            pieces.append(SpeechPiece(channel: channel, start: from, end: min(Double(end) * step + margin, Double(levels.count) * step)))
            first = nil
        }
        for (index, level) in levels.enumerated() {
            if let begin = first {
                let (quiet, length) = (Double(index - last - 1) * step, Double(index - begin) * step)
                if quiet >= pause || (length >= long && quiet >= shortPause) {
                    close(at: last + 1)
                } else if length >= longest {
                    // Nobody paused, so the cut goes to the quietest moment of the last seconds.
                    let recent = index - Int(5 / step)..<index
                    let cut = recent.min { levels[$0] < levels[$1] } ?? index
                    let end = Double(cut) * step
                    pieces.append(SpeechPiece(channel: channel, start: max(Double(begin) * step - margin, pieces.last?.end ?? 0), end: end))
                    first = cut
                }
            }
            if level > limit {
                if first == nil { first = index }
                last = index
            }
        }
        close(at: last + 1)
        return pieces
    }

    /// Above the noise of this room and microphone, within limits that hold when a recording is only speech or only silence.
    private static func speechLimit(_ levels: [Float]) -> Float {
        let heard = levels.filter { $0 > 0 }.sorted()
        guard !heard.isEmpty else { return 0 }
        return min(max(heard[heard.count / 10] * 2.5, 0.0006), 0.008)
    }
}

/// Reads a finished recording a little at a time: an hour as numbers would take a gigabyte.
nonisolated final class RecordingReader {
    /// What speech models expect.
    static let rate = 16_000.0
    private let file: AVAudioFile
    var channels: Int { Int(file.processingFormat.channelCount) }

    init(_ url: URL) throws { file = try AVAudioFile(forReading: url) }

    /// Speech of every channel in the order it began.
    func pieces() throws -> [SpeechPiece] {
        let format = file.processingFormat
        let step = AVAudioFrameCount(format.sampleRate * SpeechPieces.step)
        // A whole number of steps, so that only the last one can be shorter.
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: step * 200) else { throw SpeechProblem.unreadable }
        var levels = [[Float]](repeating: [], count: channels)
        file.framePosition = 0
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            for channel in 0..<channels {
                for start in stride(from: 0, to: buffer.frameLength, by: Int(step)) {
                    var level: Float = 0
                    vDSP_rmsqv(data[channel] + Int(start), 1, &level, vDSP_Length(min(step, buffer.frameLength - start)))
                    levels[channel].append(level)
                }
            }
        }
        return levels.enumerated().flatMap { SpeechPieces.find(in: $1, channel: $0) }.sorted { ($0.start, $0.channel) < ($1.start, $1.channel) }
    }

    /// Writes one side with the sample rate of recordings.
    func copy(_ channel: Int, into target: RecordingFile) throws {
        let format = file.processingFormat
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate * 10)),
              let resampler = Resampler(from: format.sampleRate, to: RecordingFile.rate) else { throw SpeechProblem.unreadable }
        file.framePosition = 0
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            let samples = Array(UnsafeBufferPointer(start: data[channel], count: Int(buffer.frameLength)))
            try target.write([try resampler.convert(samples, isLast: file.framePosition >= file.length)])
        }
    }

    func samples(of piece: SpeechPiece) throws -> [Float] {
        let format = file.processingFormat
        file.framePosition = min(AVAudioFramePosition(piece.start * format.sampleRate), file.length)
        let count = AVAudioFrameCount((piece.end - piece.start) * format.sampleRate)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { throw SpeechProblem.unreadable }
        // One read may return less than was asked for.
        var samples: [Float] = []
        while samples.count < Int(count), file.framePosition < file.length {
            try file.read(into: buffer, frameCount: count - AVAudioFrameCount(samples.count))
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            samples += UnsafeBufferPointer(start: data[piece.channel], count: Int(buffer.frameLength))
        }
        guard let resampler = Resampler(from: format.sampleRate, to: Self.rate) else { throw SpeechProblem.unreadable }
        return try resampler.convert(samples, isLast: true)
    }
}

/// Changes the sample rate of one channel, over any number of calls.
nonisolated final class Resampler {
    private let converter: AVAudioConverter

    init?(from: Double, to: Double) {
        guard let input = AVAudioFormat(standardFormatWithSampleRate: from, channels: 1), let output = AVAudioFormat(standardFormatWithSampleRate: to, channels: 1),
              let converter = AVAudioConverter(from: input, to: output) else { return nil }
        self.converter = converter
    }

    func convert(_ samples: [Float], isLast: Bool = false) throws -> [Float] {
        guard !samples.isEmpty else { return [] }
        let ratio = converter.outputFormat.sampleRate / converter.inputFormat.sampleRate
        guard let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: AVAudioFrameCount(Double(samples.count) * ratio) + 1024) else { return [] }
        input.frameLength = input.frameCapacity
        samples.withUnsafeBufferPointer { source in
            if let from = source.baseAddress { input.floatChannelData?[0].update(from: from, count: samples.count) }
        }
        // The converter calls the block at once and on this thread.
        nonisolated(unsafe) var given = false
        nonisolated(unsafe) let buffer = input
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            if given {
                status.pointee = isLast ? .endOfStream : .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
        if let failure { throw failure }
        guard let data = output.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: Int(output.frameLength)))
    }
}
