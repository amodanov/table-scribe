import Foundation

struct PartyNote {
    let url: URL
    let revision: Data
    var text: String { String(decoding: revision, as: UTF8.self) }

    static func load(for party: PartyRecording, from folder: URL) throws -> PartyNote? {
        let legacy = folder.appendingPathComponent(MarkdownArchive.legacyFilename(id: party.id, date: party.date))
        let files = FileManager.default
        if files.fileExists(atPath: legacy.path) {
            guard try MarkdownArchive.sessionID(at: legacy) == party.id else { throw PartyAnalysisError.archiveConflict }
            let enhanced = MarkdownArchive.enhancedURL(for: legacy)
            let url = (try? MarkdownArchive.sessionID(at: enhanced)) == party.id ? enhanced : legacy
            return try PartyNote(url: url, revision: Data(contentsOf: url))
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        var candidates = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: .skipsHiddenFiles)
        let day = MarkdownArchive.dayFolder(for: party.date, in: folder)
        if let values = try? day.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
           values.isDirectory == true, values.isSymbolicLink != true,
           let nested = files.enumerator(at: day, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) {
            candidates += nested.compactMap { $0 as? URL }
        }
        let campaign = folder.appendingPathComponent(MarkdownArchive.pathComponent(for: party.partyName))
        if let values = try? campaign.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
           values.isDirectory == true, values.isSymbolicLink != true,
           let nested = files.enumerator(at: campaign, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) {
            candidates += nested.compactMap { $0 as? URL }
        }
        let matches = Set(candidates).filter { $0.pathExtension.lowercased() == "md"
            && (try? MarkdownArchive.sessionID(at: $0)) == party.id }
        let originals = matches.filter { !MarkdownArchive.isEnhanced($0) }
        let enhanced = matches.filter(MarkdownArchive.isEnhanced)
        guard originals.count <= 1, enhanced.count <= 1 else { throw PartyAnalysisError.archiveConflict }
        if let original = originals.first, let processed = enhanced.first,
           MarkdownArchive.enhancedURL(for: original) != processed { throw PartyAnalysisError.archiveConflict }
        return try (enhanced.first ?? originals.first).map { try PartyNote(url: $0, revision: Data(contentsOf: $0)) }
    }

    static func publish(entry: HistoryEntry, party: PartyRecording,
                        folder: URL, original: PartyNote?, content: MarkdownArchive.Content = .init()) throws {
        let current = try load(for: party, from: folder)
        if let original {
            guard current?.url.path == original.url.path, current?.revision == original.revision else {
                throw PartyAnalysisError.archiveConflict
            }
            let destination = content.options.usesAI && !MarkdownArchive.isEnhanced(original.url)
                ? MarkdownArchive.enhancedURL(for: original.url) : original.url
            if destination == original.url {
                try Data(MarkdownArchive.render(entry, content: content).utf8).write(to: destination, options: .atomic)
            } else {
                guard try MarkdownArchive.save(entry, content: content, at: destination) else {
                    throw PartyAnalysisError.archiveConflict
                }
            }
            try MarkdownArchive.updateOverview(for: destination, id: entry.id, options: content.options)
        } else {
            guard current == nil else { throw PartyAnalysisError.archiveConflict }
            let report = MarkdownArchive.export([entry], to: folder, contents: [entry.id: content])
            guard report.saved > 0, report.failed == 0 else { throw PartyAnalysisError.archiveWrite(report.errorMessage) }
        }
    }
}

enum PartyAnalysisError: LocalizedError {
    case recognition, missingFluidModel(FluidModel), archiveConflict, archiveWrite(String?)

    var errorDescription: String? {
        switch self {
        case .recognition: return "Не удалось распознать запись сессии."
        case .missingFluidModel(let model): return "Скачайте \(model.title) в «Настройки» → «Распознавание» → FluidAudio"
        case .archiveConflict: return "Заметка изменилась или для этого ID найдено несколько файлов. Откройте сравнение заново."
        case .archiveWrite(let message): return message ?? "Не удалось сохранить заметку Markdown."
        }
    }
}

final class PartyReanalysis {
    private var process: Process?
    private var workDirectory: URL?
    private var fluid: FluidSpeechClient?

    func start(_ party: PartyRecording, audio: URL,
               completion: @escaping (Result<HistoryEntry, Error>) -> Void) throws {
        cancel()
        let settings = SettingsStore.load()
        let finish: (String, String?) -> Void = { text, model in
            completion(.success(HistoryEntry(id: party.id, date: party.date, text: text, raw: nil, model: model, partyName: party.partyName)))
        }
        if settings.recognitionTechnology == .fluidAudio {
            guard FluidModelStore.installed(settings.fluidModel) else {
                throw PartyAnalysisError.missingFluidModel(settings.fluidModel)
            }
            let client = FluidSpeechClient(finishDeadline: max(300, Double(party.frames) / 4_000))
            fluid = client
            client.start(model: settings.fluidModel, language: settings.language, vocabulary: settings.recognitionVocabulary)
            client.finish(audio: audio) { [weak self] text in
                self?.fluid?.unload()
                self?.fluid = nil
                if let text, !text.isEmpty { finish(text, settings.fluidModel.title) }
                else { completion(.failure(PartyAnalysisError.recognition)) }
            }
        } else {
            let directory = Paths.state.appendingPathComponent("party-analysis-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
            workDirectory = directory
            let model = WhisperModelStore.activeModel(settings: settings)?.fileName
            process = WhisperFileTranscriber.transcribe(file: audio, outputDirectory: directory) { [weak self] result in
                guard let self, workDirectory == directory else { return }
                process = nil
                workDirectory = nil
                try? FileManager.default.removeItem(at: directory)
                switch result {
                case .success(let text): finish(text, model)
                case .failure(let error): completion(.failure(error))
                }
            }
        }
    }

    func cancel() {
        if process?.isRunning == true { process?.terminate() }
        process = nil
        if let workDirectory { try? FileManager.default.removeItem(at: workDirectory) }
        workDirectory = nil
        fluid?.unload()
        fluid = nil
    }

    deinit { cancel() }
}
