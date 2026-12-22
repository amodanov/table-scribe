import Foundation

/// One serial recognizer shared by independent Discord speaker streams.
final class LiveRecognition {
    private struct Profile {
        let name: String
        let language: String
        let prompt: String
        let engine: LiveWhisperEngine
    }

    struct Turn {
        let id: Int
        let track: String
        let number: Int
        let start: Double
        var end: Double
        var stable: String
        var draft: String
        let breakBefore: Bool
        var text: String { [stable, draft].filter { !$0.isEmpty }.joined(separator: " ") }
    }

    struct Outcome {
        let turns: [SpeakerTurn]
        let model: String?
        let incomplete: Bool
    }

    private final class Stream {
        let id: Int
        let track: String
        let number: Int
        let start: Int
        let breakBefore: Bool
        var next: Int
        var audio = Data()
        var transcript = StreamingTranscript()

        init(id: Int, track: String, number: Int, start: Int, elapsed: Int, breakBefore: Bool) {
            self.id = id
            self.track = track
            self.number = number
            self.start = start
            self.next = elapsed
            self.breakBefore = breakBefore
        }
    }

    private struct Window {
        let stream: Stream
        let start: Double
        let end: Double
        let pcm: Data
        let checkpoint: Bool
        let final: Bool
        var required: Bool { checkpoint || final }
    }

    private static let bytesPerSecond = 32_000
    private static let updateBytes = 5 * bytesPerSecond
    private static let windowBytes = 25 * bytesPerSecond
    private static let overlapBytes = 10 * bytesPerSecond

    private var active: [String: Stream] = [:]
    private var queue: [Window] = []
    private var turns: [Turn] = []
    private let profile: Profile?
    private let maximumQueuedFinals: Int
    private var lastID = 0
    private var recognizing = false
    private var finishing: (() -> Void)?

    var onChange: (() -> Void)?
    var onTurns: (([Turn]) -> Void)?
    var incomplete = false {
        didSet { if incomplete != oldValue { onChange?() } }
    }
    private(set) var profileMessage: String?

    init(settings: Settings, maximumQueuedFinals: Int = 32,
         makeEngine: (String) -> LiveWhisperEngine = { WhisperServer(modelPath: $0) }) {
        self.maximumQueuedFinals = maximumQueuedFinals
        if let model = WhisperModelStore.activeModel(settings: settings) {
            profile = Profile(name: model.catalogModel?.title ?? model.fileName,
                              language: settings.language.isEmpty ? "auto" : settings.language,
                              prompt: SpeechVocabulary.prompt(settings.recognitionVocabulary),
                              engine: makeEngine(model.path))
        } else {
            profile = nil
            profileMessage = "Выберите доступную модель Whisper."
        }
    }

    func prepare() {
        onChange?()
        profile?.engine.prepare { [weak self] ready in
            self?.setProfileAvailable(ready)
        }
    }

    func accept(id: Int, track: String, number: Int, elapsed: Int, end: Int,
                voicedStart: Int, voicedEnd: Int, encodedAudio: String,
                turnID: Int, final: Bool, breakBefore: Bool = false) {
        // Event IDs detect transport loss. A turn ID stays constant across updates.
        guard id > lastID, (1...256).contains(number), !track.isEmpty, track.utf8.count <= 256,
              (0...86_400_000).contains(elapsed), end >= elapsed, end - elapsed <= 5_200,
              voicedStart >= 0, voicedStart < voicedEnd, voicedEnd <= end,
              encodedAudio.utf8.count <= 225_000, let pcm = Data(base64Encoded: encodedAudio),
              pcm.count % 2 == 0, abs(pcm.count - (end - elapsed) * 32) < 32,
              final || pcm.count == Self.updateBytes, profile != nil else {
            incomplete = true
            return
        }
        lastID = id
        if id == turnID, active[track] == nil, elapsed <= voicedStart {
            active[track] = Stream(id: id, track: track, number: number, start: voicedStart,
                                   elapsed: elapsed, breakBefore: breakBefore)
        }
        guard let stream = active[track], stream.id == turnID, stream.number == number,
              stream.start == voicedStart, stream.next == elapsed else {
            incomplete = true
            return
        }
        stream.next = end
        let offset = Double(elapsed) / 1000 - Double(stream.audio.count) / Double(Self.bytesPerSecond)
        // At most 200 ms of trailing silence can extend past the window.
        stream.audio.append(pcm.prefix(Self.windowBytes - stream.audio.count))
        guard !stream.audio.isEmpty else { incomplete = true; return }
        let window = Window(stream: stream, start: offset, end: Double(voicedEnd) / 1000,
                            pcm: stream.audio, checkpoint: !final && stream.audio.count == Self.windowBytes,
                            final: final)
        if final {
            active.removeValue(forKey: track)
            stream.audio = Data()
        } else if window.checkpoint {
            stream.audio = Data(stream.audio.suffix(Self.overlapBytes))
        }

        // A preview is replaceable. A checkpoint is the last chance to recognize
        // the audio about to leave the buffer, so it has the same priority as a final.
        queue.removeAll { !$0.required && $0.stream === stream }
        if window.required {
            let index = queue.firstIndex { !$0.required } ?? queue.endIndex
            guard index < maximumQueuedFinals else { incomplete = true; return }
            queue.insert(window, at: index)
        } else {
            queue.append(window)
        }
        pump()
    }

    // Keep individual turns so that a late result from another speaker can split
    // adjacent blocks again. Use the same grouping for the live feed and Markdown.
    private func grouped(_ input: ArraySlice<Turn>) -> [Turn] {
        var result: [Turn] = []
        for turn in input {
            if let last = result.last, !turn.breakBefore,
               TrackTranscriber.canJoin(last.track, turn.track, gapMilliseconds: ((turn.start - last.end) * 1000).rounded()) {
                let index = result.count - 1
                result[index].stable = [last.text, turn.stable].filter { !$0.isEmpty }.joined(separator: " ")
                result[index].draft = turn.draft
                result[index].end = max(last.end, turn.end)
            } else {
                result.append(turn)
            }
        }
        return result
    }

    func finish(aliases: [String: String], players: [String: String],
                completion: @escaping (Outcome) -> Void) {
        if !active.isEmpty { incomplete = true }
        finishing = { [weak self] in
            guard let self else { return }
            let completed = grouped(turns[...]).map { turn in
                let name = aliases[turn.track]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return SpeakerTurn(profileID: nil, text: turn.text, timing: .init(start: turn.start, end: turn.end),
                                   sourceName: name.isEmpty ? "Дорожка \(turn.number)" : name,
                                   playerName: players[turn.track])
            }
            completion(Outcome(turns: completed, model: profile?.name, incomplete: incomplete))
        }
        pump()
    }

    private func setProfileAvailable(_ available: Bool) {
        let message: String? = available ? nil : "Модель Whisper не загрузилась."
        guard message != profileMessage else { return }
        profileMessage = message
        onChange?()
    }

    private func pump() {
        guard !recognizing else { return }
        guard !queue.isEmpty, let profile else {
            let done = finishing
            finishing = nil
            done?()
            return
        }
        let window = queue.removeFirst()
        // The last update may end exactly at the final voiced sample. Both
        // use the same decoder settings, so there is no new speech to infer.
        if window.final, let index = turns.lastIndex(where: { $0.id == window.stream.id }),
           turns[index].end == window.end {
            turns[index].stable = turns[index].text
            turns[index].draft = ""
            onTurns?(grouped(turns.suffix(160)))
            pump()
            return
        }
        recognizing = true
        profile.engine.prepare { [weak self] ready in
            guard let self, let profile = self.profile else { return }
            self.setProfileAvailable(ready)
            guard ready else {
                self.resolve(window, result: .failure(URLError(.cannotConnectToHost)))
                return
            }
            profile.engine.recognize(window.pcm, language: profile.language, prompt: profile.prompt) { [weak self] result in
                self?.resolve(window, result: result)
            }
        }
    }

    private func resolve(_ window: Window, result: Result<WhisperTranscript, Error>) {
        recognizing = false
        let stream = window.stream
        switch result {
        case .success(let response):
            if response.text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) {
                stream.transcript.update(response, from: window.start, to: window.end,
                                         checkpoint: window.checkpoint, final: window.final)
                let turn = Turn(id: stream.id, track: stream.track, number: stream.number,
                                start: Double(stream.start) / 1000, end: window.end,
                                stable: stream.transcript.stableText, draft: stream.transcript.previewText,
                                breakBefore: stream.breakBefore)
                if let index = turns.lastIndex(where: { $0.id == turn.id }) {
                    turns[index] = turn
                } else {
                    let index = turns.lastIndex { ($0.start, $0.id) < (turn.start, turn.id) }
                    turns.insert(turn, at: index.map { $0 + 1 } ?? 0)
                }
                onTurns?(grouped(turns.suffix(160)))
            } else if window.checkpoint || (window.final && turns.contains(where: { $0.id == stream.id })) {
                incomplete = true
            }
        case .failure:
            if window.required { incomplete = true }
        }
        pump()
    }
}
