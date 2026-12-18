import Foundation

/// Хранит состояние расшифровки Discord, пока запись сохраняется на диск.
final class RecordingResults {
    enum State {
        case empty
        case processing(String)
        case ready(String)
        case failed(String)
    }

    static let shared = RecordingResults()
    private(set) var state: State = .empty {
        didSet { onChange?() }
    }
    var onChange: (() -> Void)?

    var usesModels: Bool {
        if case .processing = state { return true }
        return false
    }

    func restoreLatest(in root: URL = Paths.sessionRecordings) {
        guard case .empty = state, let directory = Self.latestRecording(in: root),
              !FileManager.default.fileExists(atPath: TrackTranscriber.resultURL(in: directory).path) else { return }
        transcribe(directory, settings: SettingsStore.load())
    }

    func recordingSaved(in directory: URL, manifest: TrackRecording.Manifest, live: LiveRecognition?, settings: Settings) {
        guard let live else { transcribe(directory, settings: settings); return }
        var aliases: [String: String] = [:]
        var players: [String: String] = [:]
        for track in manifest.tracks {
            aliases[track.trackIdentifier] = track.sourceName
            players[track.trackIdentifier] = track.playerName
        }
        state = .processing("Распознаём оставшиеся реплики")
        live.finish(aliases: aliases, players: players) { [self, live] output in
            live.onChange = nil
            if output.incomplete {
                transcribe(directory, settings: settings)
                return
            }
            guard !output.turns.isEmpty else {
                state = .failed("В сохранённых дорожках не обнаружено речи.")
                return
            }
            do {
                let entry = HistoryEntry(id: manifest.id, date: manifest.startedAt,
                                         text: output.turns.map(\.text).joined(separator: "\n"),
                                         raw: nil, model: output.model,
                                         speakerTurns: output.turns, partyName: manifest.partyName, campaignID: manifest.campaignID)
                try TrackTranscriber.write(entry, in: directory)
                publish(entry, message: "Расшифровка готова.")
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    private func publish(_ entry: HistoryEntry, message: String) {
        HistoryStore.shared.load()
        HistoryStore.shared.add(text: entry.text, raw: entry.raw, model: entry.model,
                                id: entry.id, date: entry.date, speakerTurns: entry.speakerTurns, partyName: entry.partyName, campaignID: entry.campaignID)
        state = .ready(message)
    }

    private func transcribe(_ directory: URL, settings: Settings) {
        state = .processing("Подготавливаем дорожки к расшифровке…")
        TrackTranscriber.start(in: directory, settings: settings) { [weak self] finished, total in
            self?.state = .processing("Обработано дорожек: \(finished) из \(total).")
        } completion: { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let output):
                let message = output.failedTracks == 0 ? "Расшифровка готова."
                    : "Расшифровка готова частично. Дорожек с ошибкой: \(output.failedTracks)."
                publish(output.entry, message: message)
            case .failure(let error):
                Log.write("discord: расшифровка не готова: \(error.localizedDescription)")
                state = .failed(error.localizedDescription)
            }
        }
    }

    private static func latestRecording(in root: URL) -> URL? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey]
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys),
            options: .skipsHiddenFiles)) ?? []
        let candidates = folders.compactMap { url -> (url: URL, date: Date)? in
            guard UUID(uuidString: url.lastPathComponent) != nil,
                  let values = try? url.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink != true else { return nil }
            return (url, values.creationDate ?? .distantPast)
        }
        return candidates.sorted { $0.date > $1.date }.lazy.map(\.url).first {
            (try? TrackRecording.Manifest.load(from: $0))?.source == "discord"
        }
    }
}
