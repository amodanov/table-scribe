import Foundation

/// Recognizes completed Discord utterances in order of arrival using the session's model.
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
        let end: Double
        let text: String
    }

    struct Outcome {
        let turns: [SpeakerTurn]
        let model: String?
        let incomplete: Bool
    }

    private struct Utterance {
        let id: Int
        let track: String
        let number: Int
        let start: Double
        let end: Double
        let pcm: Data
    }

    private let profile: Profile?
    private let maximumQueuedFinals: Int
    private var queue: [Utterance] = []
    private var turns: [Turn] = []
    private var lastID = 0
    private var recognizing = false
    private var finishing: (() -> Void)?

    var onChange: (() -> Void)?
    var onFinalTurn: ((Turn) -> Void)?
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
                voicedStart: Int, voicedEnd: Int, encodedAudio: String) {
        guard id > lastID, (1...256).contains(number), !track.isEmpty, track.utf8.count <= 256,
              (0...86_400_000).contains(elapsed), end >= elapsed, end - elapsed <= 18_000,
              elapsed <= voicedStart, voicedStart < voicedEnd, voicedEnd <= end,
              encodedAudio.utf8.count <= 700_000, let pcm = Data(base64Encoded: encodedAudio),
              !pcm.isEmpty, pcm.count % 2 == 0, pcm.count <= 16 * 32_000 + 2048,
              profile != nil, queue.count < maximumQueuedFinals else {
            incomplete = true
            return
        }
        lastID = id
        queue.append(Utterance(id: id, track: track, number: number,
                               start: Double(voicedStart) / 1000, end: Double(voicedEnd) / 1000, pcm: pcm))
        pump()
    }

    func finish(aliases: [String: String], players: [String: String],
                completion: @escaping (Outcome) -> Void) {
        finishing = { [weak self] in
            guard let self else { return }
            let fragments = turns.sorted { ($0.start, $0.id) < ($1.start, $1.id) }.map { turn in
                let name = aliases[turn.track]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return TrackTranscriber.Fragment(trackIdentifier: turn.track,
                                                 start: (turn.start * 1000).rounded(), end: (turn.end * 1000).rounded(),
                                                 text: turn.text, sourceName: name.isEmpty ? "Дорожка \(turn.number)" : name,
                                                 playerName: players[turn.track])
            }
            completion(Outcome(turns: TrackTranscriber.assembleTurns(fragments),
                               model: profile?.name, incomplete: incomplete))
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
        let utterance = queue.removeFirst()
        recognizing = true
        profile.engine.prepare { [weak self] ready in
            guard let self, let profile = self.profile else { return }
            self.setProfileAvailable(ready)
            guard ready else {
                self.resolve(utterance, result: .failure(URLError(.cannotConnectToHost)))
                return
            }
            profile.engine.recognize(utterance.pcm, language: profile.language, prompt: profile.prompt) { [weak self] result in
                self?.resolve(utterance, result: result)
            }
        }
    }

    private func resolve(_ utterance: Utterance, result: Result<String, Error>) {
        recognizing = false
        switch result {
        case .success(let text):
            if !text.isEmpty {
                let turn = Turn(id: utterance.id, track: utterance.track, number: utterance.number,
                                start: utterance.start, end: utterance.end, text: text)
                turns.append(turn)
                onFinalTurn?(turn)
            }
        case .failure:
            incomplete = true
        }
        pump()
    }
}
