import Foundation

/// Одна запись истории распознавания.
struct HistoryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let text: String
    let raw: String?
    let model: String?
    var speakerTurns: [SpeakerTurn]? = nil
    var partyName: String? = nil
    var campaignID: UUID? = nil

    var displayText: String {
        guard let speakerTurns, !speakerTurns.isEmpty else { return text }
        return speakerTurns.map { $0.displayName + "\n" + $0.text }.joined(separator: "\n\n")
    }
}

final class HistoryStore {
    static let shared = HistoryStore()
    static let archiveDidFinish = Notification.Name("TableScribeArchiveDidFinish")
    private let archiveQueue = DispatchQueue(label: "TableScribe.MarkdownArchive", qos: .utility)
    private(set) var archiveReport: MarkdownArchive.Report?
    private var pendingArchiveJobs: Set<UUID> = []
    var hasPendingArchiveJobs: Bool { !pendingArchiveJobs.isEmpty }
    private var archiveCompletion: (() -> Void)?
    private var canSave = true

    private(set) var entries: [HistoryEntry] = []
    private let url = Paths.history

    private init() {
        load()
    }

    func load() {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            canSave = (error as? CocoaError)?.code == .fileReadNoSuchFile
            if !canSave { Log.write("history: не удалось прочитать записи: \(error.localizedDescription)") }
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let stored = try? decoder.decode([HistoryEntry].self, from: data) else {
            canSave = false
            Log.write("history: сохранённые записи не читаются. Файл сохранён без изменений.")
            return
        }
        canSave = true
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        entries = stored.map { entry in
            var entry = entry
            entry.speakerTurns = entry.speakerTurns?.map(LegacyTranscriptNames.resolve)
            return entry
        }
        entries.sort { $0.date > $1.date }
    }

    func add(text: String, raw: String?, model: String?, id: UUID = UUID(), date: Date = Date(),
             speakerTurns: [SpeakerTurn]? = nil, partyName: String? = nil, campaignID: UUID? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !entries.contains(where: { $0.id == id }) else { return }

        let settings = SettingsStore.load()
        let entry = HistoryEntry(id: id, date: date, text: trimmed,
                                 raw: raw, model: model, speakerTurns: speakerTurns, partyName: partyName, campaignID: campaignID)
        if settings.historyEnabled {
            entries.insert(entry, at: 0)
            save()
            Log.write("history: добавлена запись, всего \(entries.count)")
        }
        if let folder = settings.historyArchiveFolder, !folder.isEmpty {
            archive(entry, to: URL(fileURLWithPath: folder, isDirectory: true),
                    includePlayer: settings.markdownOptions.includePlayer)
        }
    }

    func performArchiveEdit(_ edit: () throws -> Void) rethrows {
        try archiveQueue.sync(execute: edit)
    }

    func replaceExisting(_ entry: HistoryEntry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        entries[index] = entry
        save()
    }

    func finishPendingArchive(_ completion: @escaping () -> Void) -> Bool {
        guard !pendingArchiveJobs.isEmpty else { return false }
        archiveCompletion = completion
        return true
    }

    private func archive(_ entry: HistoryEntry, to folder: URL, includePlayer: Bool) {
        guard pendingArchiveJobs.insert(entry.id).inserted else { return }
        let history = entries
        archiveQueue.async { [self] in
            let content = MarkdownArchive.Content(options: .init(includePlayer: includePlayer))
            let report = MarkdownArchive.export([entry], to: folder, contents: [entry.id: content])
            Task.detached(priority: .utility) { [self] in
                var update: ChronicleIndex.Update?
                defer { completeArchive(entry.id, report: report, update: update) }
                guard report.errorMessage == nil, let id = entry.campaignID else { return }
                let catalog = CampaignCatalog.load()
                guard let campaign = catalog.campaigns.first(where: { $0.id == id }) else { return }
                do {
                    let scope = try CampaignChronicle.Scope(campaign: campaign, catalog: catalog, archive: folder.path)
                    update = try await ChronicleIndex.shared.load(scope, history: history)
                } catch { Log.write("chronicle: не удалось обновить индекс после записи") }
            }
        }
    }

    private func completeArchive(_ id: UUID, report: MarkdownArchive.Report, update: ChronicleIndex.Update?) {
        DispatchQueue.main.async { [self] in
            pendingArchiveJobs.remove(id)
            archiveReport = report
            if let error = report.errorMessage { Log.write("history: ошибка архива: \(error)") }
            NotificationCenter.default.post(name: Self.archiveDidFinish, object: self, userInfo: update.map { ["update": $0] })
            if pendingArchiveJobs.isEmpty {
                let done = archiveCompletion
                archiveCompletion = nil
                done?()
            }
        }
    }

    private func save() {
        guard canSave else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(entries)
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                   ofItemAtPath: url.path)
        } catch {
            Log.write("history: ошибка сохранения: \(error.localizedDescription)")
        }
    }

}
