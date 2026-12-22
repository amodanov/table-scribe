import Foundation

enum TrackTranscriber {
    struct Outcome {
        let entry: HistoryEntry
        let failedTracks: Int
    }

    struct Fragment {
        let trackIdentifier: String
        let start: Double
        var end: Double
        var text: String
        let sourceName: String
        let playerName: String?

        var turn: SpeakerTurn {
            SpeakerTurn(profileID: nil, text: text,
                        timing: .init(start: start / 1_000, end: end / 1_000),
                        sourceName: sourceName, playerName: playerName)
        }
    }

    private struct Transcript: Decodable {
        let transcription: [Segment]
        struct Segment: Decodable {
            let text: String
            let offsets: Offsets
        }
        struct Offsets: Decodable {
            let from: Int
            let to: Int
        }
    }
    private static let queue = DispatchQueue(label: "TableScribe.TrackTranscriber", qos: .utility)

    private enum Failure: LocalizedError {
        case model, unreadableTrack, whisper, noTracks, noSpeech

        var errorDescription: String? {
            switch self {
            case .model: return "Выберите или скачайте модель Whisper в разделе «Модели»."
            case .unreadableTrack: return "Не удалось прочитать аудиодорожку."
            case .whisper: return "Whisper не смог обработать аудиодорожку."
            case .noTracks: return "Ни одну дорожку не удалось обработать. Аудиофайлы сохранены."
            case .noSpeech: return "В сохранённых дорожках не обнаружено речи. Аудиофайлы можно прослушать отдельно."
            }
        }
    }

    static func resultURL(in directory: URL) -> URL {
        directory.appendingPathComponent("transcript.md")
    }

    static func write(_ entry: HistoryEntry, in directory: URL) throws {
        let markdown = MarkdownArchive.render(entry)
        let target = resultURL(in: directory)
        try Data(markdown.utf8).write(to: target, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    }

    static func start(in directory: URL, settings: Settings,
                      progress: @escaping (Int, Int) -> Void,
                      completion: @escaping (Result<Outcome, Error>) -> Void) {
        queue.async {
            let result = Result {
                let output = try transcribe(in: directory, settings: settings) { finished, total in
                    DispatchQueue.main.async { progress(finished, total) }
                }
                try write(output.entry, in: directory)
                return output
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func transcribe(in directory: URL, settings: Settings,
                                   progress: (Int, Int) -> Void) throws -> Outcome {
        let files = FileManager.default
        let manifest = try TrackRecording.Manifest.load(from: directory)
        guard !manifest.tracks.isEmpty else { throw Failure.noTracks }
        guard let model = WhisperModelStore.activeModel(settings: settings),
              let whisper = WhisperModelStore.bundledCLI else { throw Failure.model }
        let work = Paths.state.appendingPathComponent("transcript-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: work) }

        var arguments = ["-m", model.path, "-l", settings.language.isEmpty ? "auto" : settings.language, "-t", "8", "-oj", "-sns"]
        if let vad = WhisperModelStore.bundledVAD, files.fileExists(atPath: vad.path) {
            arguments += ["--vad", "-vm", vad.path, "-vspd", String(DiscordSpeechLevel.minimumDurationMilliseconds)]
        }
        let prompt = SpeechVocabulary.prompt(settings.recognitionVocabulary)
        if !prompt.isEmpty { arguments += ["--prompt", prompt] }

        var fragments: [Fragment] = []
        var failed = 0
        var lastFailure: Error?
        var useCPU = false
        for (index, track) in manifest.tracks.enumerated() {
            let output = work.appendingPathComponent("transcript-\(index)")
            let json = output.appendingPathExtension("json")
            defer { progress(index + 1, manifest.tracks.count) }
            do {
                let audio = directory.appendingPathComponent(track.file)
                guard (1...256).contains(track.number), track.startedAfterMilliseconds >= 0,
                      audio.lastPathComponent == track.file, audio.pathExtension == "wav",
                      let properties = try? audio.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                      properties.isRegularFile == true, properties.isSymbolicLink != true else {
                    throw Failure.unreadableTrack
                }
                let levels = try DiscordSpeechLevel.Track(url: audio)
                guard levels.hasSpeech() else { continue }
                let recognize = arguments + ["-of", output.path, "-f", audio.path]
                if !useCPU, try !run(whisper, recognize) {
                    try? files.removeItem(at: json)
                    useCPU = true
                }
                if useCPU, try !run(whisper, recognize + ["-ng"]) { throw Failure.whisper }
                let speech = try JSONDecoder().decode(Transcript.self, from: Data(contentsOf: json))
                let name = track.sourceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let sourceName = name.isEmpty ? "Дорожка \(track.number)" : name
                let startOfTrack = Double(track.startedAfterMilliseconds)
                fragments += speech.transcription.compactMap { segment in
                    let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, let audible = levels.speechBounds(from: segment.offsets.from, to: segment.offsets.to)
                    else { return nil }
                    return Fragment(trackIdentifier: track.trackIdentifier,
                                    start: startOfTrack + Double(audible.lowerBound), end: startOfTrack + Double(audible.upperBound),
                                    text: text, sourceName: sourceName, playerName: track.playerName)
                }
            } catch {
                failed += 1
                lastFailure = error
                Log.write("discord: дорожка \(track.number), ошибка распознавания: \(error.localizedDescription)")
            }
        }

        let turns = assembleTurns(fragments)
        guard !turns.isEmpty else {
            if failed == manifest.tracks.count { throw lastFailure ?? Failure.noTracks }
            throw Failure.noSpeech
        }
        let entry = HistoryEntry(id: manifest.id, date: manifest.startedAt,
                                 text: turns.map(\.text).joined(separator: "\n"),
                                 raw: nil, model: model.fileName, speakerTurns: turns, partyName: manifest.partyName, campaignID: manifest.campaignID)
        return Outcome(entry: entry, failedTracks: failed)
    }

    static func canJoin(_ previous: String, _ current: String, gapMilliseconds: Double) -> Bool {
        !current.isEmpty && previous == current && gapMilliseconds <= 1_200
    }

    static func assembleTurns(_ fragments: [Fragment]) -> [SpeakerTurn] {
        let ordered = fragments.sorted { $0.start < $1.start }

        var grouped: [Fragment] = []
        for fragment in ordered where fragment.text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) {
            let previousIndex = grouped.count - 1
            if let previous = grouped.last,
               canJoin(previous.trackIdentifier, fragment.trackIdentifier, gapMilliseconds: fragment.start - previous.end) {
                grouped[previousIndex].text += " " + fragment.text
                grouped[previousIndex].end = max(previous.end, fragment.end)
            } else {
                grouped.append(fragment)
            }
        }
        return grouped.map(\.turn)
    }

    private static func run(_ executable: URL, _ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
