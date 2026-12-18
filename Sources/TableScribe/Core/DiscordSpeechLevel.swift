import Foundation

/// RunVoice checks PCM16 at 16 kHz in 20 ms windows and requires 80 ms above the threshold.
enum DiscordSpeechLevel {
    static let minimumDbfs: Double = -55
    static let minimumDurationMilliseconds = 80
    static let minimumSamples = minimumDurationMilliseconds * 16
    static let frameSamples = 320

    static func hasSpeech(in pcm: UnsafeRawBufferPointer, samples: Range<Int>) -> Bool {
        let minimumPower = samplePower(at: minimumDbfs)
        var voiced = 0
        for offset in stride(from: samples.lowerBound, to: samples.upperBound, by: frameSamples) {
            let frame = offset..<min(samples.upperBound, offset + frameSamples)
            if power(in: pcm, samples: frame) >= minimumPower {
                voiced += frame.count
                if voiced >= minimumSamples { return true }
            }
        }
        return false
    }

    static func power(in pcm: UnsafeRawBufferPointer, samples: Range<Int>) -> Double {
        guard !samples.isEmpty else { return 0 }
        var energy: Double = 0
        for index in samples {
            let value = Double(Int16(littleEndian: pcm.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)))
            energy += value * value
        }
        return energy / Double(samples.count)
    }

    static func samplePower(at dbfs: Double) -> Double {
        pow(32_768 * pow(10, dbfs / 20), 2)
    }

    /// The Discord worker writes a 44-byte PCM16 WAV header and keeps the original waveform.
    struct Track {
        private let wav: Data
        private let sampleCount: Int

        init(url: URL) throws {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count >= 44, data.prefix(4).elementsEqual("RIFF".utf8),
                  data[8..<16].elementsEqual("WAVEfmt ".utf8),
                  data[36..<40].elementsEqual("data".utf8),
                  data[20..<28].elementsEqual([1, 0, 1, 0, 128, 62, 0, 0]),
                  data[34..<36].elementsEqual([16, 0]) else { throw CocoaError(.fileReadCorruptFile) }
            wav = data
            sampleCount = (data.count - 44) / 2
        }

        func hasSpeech(from milliseconds: Int = 0, to end: Int = .max) -> Bool {
            guard let samples = sampleRange(from: milliseconds, to: end) else { return false }
            return wav.withUnsafeBytes { bytes in
                let pcm = UnsafeRawBufferPointer(rebasing: bytes[44...])
                return DiscordSpeechLevel.hasSpeech(in: pcm, samples: samples)
            }
        }

        // Whisper can assign silence to either side of a segment boundary.
        func speechBounds(from start: Int, to end: Int) -> Range<Int>? {
            guard let samples = sampleRange(from: start, to: end) else { return nil }
            return wav.withUnsafeBytes { bytes in
                let pcm = UnsafeRawBufferPointer(rebasing: bytes[44...])
                let threshold = DiscordSpeechLevel.samplePower(at: minimumDbfs)
                let frames = stride(from: samples.lowerBound, to: samples.upperBound, by: frameSamples)
                func window(_ offset: Int) -> Range<Int> {
                    offset..<min(samples.upperBound, offset + frameSamples)
                }
                var first: Int?
                var voiced = 0
                for offset in frames {
                    let frame = window(offset)
                    guard DiscordSpeechLevel.power(in: pcm, samples: frame) >= threshold else { continue }
                    if first == nil { first = offset }
                    voiced += frame.count
                    if voiced >= minimumSamples { break }
                }
                guard let first, voiced >= minimumSamples else { return nil }
                let lastOffset = samples.lowerBound + (samples.count - 1) / frameSamples * frameSamples
                let last = stride(from: lastOffset, through: first, by: -frameSamples).first {
                    DiscordSpeechLevel.power(in: pcm, samples: window($0)) >= threshold
                } ?? first
                return (first / 16)..<((window(last).upperBound + 15) / 16)
            }
        }

        private func sampleRange(from start: Int, to end: Int) -> Range<Int>? {
            let lower = min(max(0, start), sampleCount / 16) * 16
            let upper = end >= (sampleCount + 15) / 16 ? sampleCount : max(0, end) * 16
            return lower < upper ? lower..<upper : nil
        }
    }
}
