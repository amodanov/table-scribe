import Foundation

/// Local times in whisper-server's verbose_json response.
struct WhisperTranscript: Decodable {
    let text: String
    struct Segment: Decodable {
        let start: Double
        let end: Double
        let text: String
    }
    struct Word: Decodable {
        let start: Double
        let end: Double
        let word: String
    }
    let segments: [Segment]?
    let words: [Word]?

    init(text: String) {
        self.text = text
        segments = nil
        words = nil
    }

    private enum CodingKeys: String, CodingKey { case text, segments, words }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        text = try data.decode(String.self, forKey: .text)
        // Optional timing metadata varies between whisper.cpp builds.
        segments = try? data.decode([Segment].self, forKey: .segments)
        words = try? data.decode([Word].self, forKey: .words)
    }
}

/// One speaker turn. Only the unconfirmed suffix can change between updates.
struct StreamingTranscript {
    private struct Token {
        let text: String
        let key: String
        let time: Double
        init(_ text: String, _ time: Double) {
            self.text = text
            self.key = text.lowercased().trimmingCharacters(in: .punctuationCharacters)
            self.time = time
        }
    }

    private var confirmed: [Token] = []
    private var draft: [Token] = []
    var stableText: String { confirmed.map(\.text).joined(separator: " ") }
    var previewText: String { draft.map(\.text).joined(separator: " ") }

    mutating func update(_ result: WhisperTranscript, from start: Double, to end: Double,
                         checkpoint: Bool, final: Bool) {
        let tokens = Self.tokens(result, from: start, to: end)
        guard !tokens.isEmpty else { return }
        let tail = tokens.dropFirst(boundary(in: tokens))
        // LocalAgreement-2 on the unconfirmed portion of consecutive hypotheses.
        var count = zip(draft, tail).prefix { $0.key == $1.key }.count
        if final {
            count = tail.count
        } else {
            // A checkpoint retires 15 s of a 25 s window. Keep a margin on both
            // sides of the splice even when the queue skipped every preview.
            if checkpoint {
                count = max(count, tail.prefix { $0.time < end - 5 }.count)
            }
            // Never freeze a word cut off at the right edge.
            count = min(count, tail.prefix { $0.time < end - 0.5 }.count)
        }
        confirmed.append(contentsOf: tail.prefix(count))
        draft = Array(tail.dropFirst(count))
    }

    /// Find the end of the stable prefix in a possibly shifted window.
    /// Prefer a matching phrase over a time-only cut, especially with VAD jitter.
    private func boundary(in tokens: [Token]) -> Int {
        guard let last = confirmed.last else { return 0 }
        let suffix = confirmed.suffix(12).reversed()
        var best = tokens.prefix { $0.time <= last.time }.count
        var score = 0.0
        for index in tokens.indices where tokens[index].key == last.key {
            let distance = abs(tokens[index].time - last.time)
            let length = zip(suffix, tokens[...index].reversed()).prefix { $0.key == $1.key }.count
            guard distance <= (length >= 3 ? 4 : 1.5) else { continue }
            let candidate = Double(length) - distance * 0.5
            if candidate > score {
                score = candidate
                best = index + 1
            }
        }
        return best
    }

    private static func tokens(_ result: WhisperTranscript, from start: Double, to end: Double) -> [Token] {
        let text = result.text.split(whereSeparator: \.isWhitespace).map(String.init)
        func interpolate(_ words: [String], _ from: Double, _ to: Double) -> [Token] {
            words.enumerated().map { index, word in
                Token(word, from + (Double(index) + 0.5) * (to - from) / Double(words.count))
            }
        }
        // Some builds return subword tokens, or VAD-relative word times.
        // Preserve the original spacing and spelling in those cases.
        if let words = result.words, let last = words.last, words.count == text.count,
           zip(words, text).allSatisfy({ $0.word.trimmingCharacters(in: .whitespaces) == $1 }),
           last.end > 0, last.end <= end - start + 0.5,
           words.allSatisfy({ $0.start >= 0 && $0.end >= $0.start }),
           zip(words, words.dropFirst()).allSatisfy({ $0.end <= $1.end && $0.start <= $1.start }) {
            return zip(text, words).map { Token($0, start + ($1.start + $1.end) / 2) }
        }
        if let segments = result.segments, !segments.isEmpty,
           segments.allSatisfy({ $0.start >= 0 && $0.end > $0.start && $0.start < end - start }) {
            let parts = segments.flatMap { segment in
                interpolate(segment.text.split(whereSeparator: \.isWhitespace).map(String.init),
                            start + segment.start, min(end, start + segment.end))
            }
            if parts.map(\.text) == text { return parts }
        }
        return interpolate(text, start, end)
    }
}
