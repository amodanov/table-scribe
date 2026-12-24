import Foundation

if CommandLine.arguments.dropFirst().first == "app-server" {
    try simulateChronicleCodex()
    exit(0)
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("tablescribe-catalog-\(UUID())")
try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: root) }

// Replicas in the exported Markdown need the same loudness gate as the live view.
let wavURL = root.appendingPathComponent("discord-levels.wav")
var pcm = Data()
for (amplitude, count) in [(Int16(40), 16000), (Int16(-120), 1280), (Int16(40), 6400)] {
    var sample = amplitude.littleEndian
    let bytes = withUnsafeBytes(of: &sample) { Data($0) }
    for _ in 0..<count { pcm.append(bytes) }
}
try PCM16Wave.wav(pcm: pcm).write(to: wavURL)
let levels = try DiscordSpeechLevel.Track(url: wavURL)
precondition(!levels.hasSpeech(from: 0, to: 1000))
precondition(!levels.hasSpeech(from: 1000, to: 1060))
precondition(levels.hasSpeech(from: 1000, to: 1080))
precondition(!levels.hasSpeech(from: 1080, to: 1480))
precondition(levels.hasSpeech())
precondition(levels.speechBounds(from: 0, to: 1480) == 1_000..<1_080)
precondition(levels.speechBounds(from: 1000, to: 1060) == nil)

func discordFragment(_ track: String, _ text: String, _ start: Double, _ end: Double) -> TrackTranscriber.Fragment {
    .init(trackIdentifier: track, start: start, end: end, text: text,
          sourceName: "Совпадающее имя", playerName: track)
}

let discordFragments = [
    discordFragment("A", "Раз.", 0, 1000),
    discordFragment("B", "...", 1700, 1800),
    discordFragment("A", "Два.", 2200, 3100),
    discordFragment("A", "Три.", 4301, 5000),
    discordFragment("B", "Подожди.", 4750, 5100),
    discordFragment("A", "Четыре.", 5200, 5800)
]
let discordTurns = TrackTranscriber.assembleTurns(Array(discordFragments.reversed()))
precondition(discordTurns.map(\.text) == ["Раз. Два.", "Три.", "Подожди.", "Четыре."])
precondition(discordTurns.map(\.playerName) == ["A", "A", "B", "A"])
precondition(discordTurns[0].timing == .init(start: 0, end: 3.1))

// Настройки до появления переключателя сохраняют прежнее поведение словаря.
let priorRecognition = Data(#"{"speechVocabulary":["Баровия"],"apiRecognitionModel":"old","hotkeyToggle":"old"}"#.utf8)
var vocabularySettings = try JSONDecoder().decode(Settings.self, from: priorRecognition)
precondition(vocabularySettings.useSpeechVocabulary && vocabularySettings.recognitionVocabulary == ["Баровия"])
vocabularySettings.useSpeechVocabulary = false
vocabularySettings = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(vocabularySettings))
precondition(!vocabularySettings.useSpeechVocabulary && vocabularySettings.recognitionVocabulary.isEmpty)
precondition(vocabularySettings.speechVocabulary == ["Баровия"])
vocabularySettings.useSpeechVocabulary = true
vocabularySettings.recognitionTechnology = .fluidAudio
vocabularySettings.fluidModel = .parakeet
precondition(vocabularySettings.recognitionVocabulary.isEmpty)
vocabularySettings.fluidModel = .nemotron
precondition(vocabularySettings.recognitionVocabulary == ["Баровия"])

// A cleared SQLite catalog must stay empty, even with its legacy backup present.
let legacyCharacters = root.appendingPathComponent("old-characters.json")
let migratedID = UUID()
let legacyCatalog = CharacterStore.Catalog(characters: [.init(id: migratedID, name: "Корнелия")])
try JSONEncoder().encode(legacyCatalog).write(to: legacyCharacters)
let migratedStore = CharacterStore(url: legacyCharacters)
precondition(migratedStore.characters.first?.id == migratedID)
try migratedStore.clearCharacters()
precondition(CharacterStore(url: legacyCharacters).characters.isEmpty)
let db = CatalogDatabase(url: root.appendingPathComponent("catalog.sqlite"))
let prior = try db.vocabulary(legacy: ["Ном", "Арчибальд"])
precondition(prior == ["Ном", "Арчибальд"])
try db.saveVocabulary(["Корнелия"]) {}
do { try db.saveVocabulary(["Сбой"]) { throw CampaignCatalog.EditingError.unavailable } }
catch CampaignCatalog.EditingError.unavailable {}
let words = try db.vocabulary(legacy: ["Старое"])
precondition(words == ["Корнелия"])
try db.saveCampaigns([Campaign(id: migratedID, name: "Компания", lastDiscordChannelID: "123")], selected: migratedID)
let savedCampaigns = try db.campaigns()
precondition(savedCampaigns?.0.first?.lastDiscordChannelID == "123" && savedCampaigns?.1 == migratedID)
print("OK: миграция SQLite, откат словаря и сохранение выбора кампании")

let path = root.appendingPathComponent("characters.json")
let catalog = CharacterStore(url: path)
for name in ["Мираз", "Арддракар", "Арчибальд", "Тристан"] {
    try catalog.saveCharacter(id: nil, name: name)
}
let ids = Dictionary(uniqueKeysWithValues: catalog.characters.map { ($0.name, $0.id) })
try catalog.saveGroup(id: nil, nicknames: ["Алексей", " Лёха ", "лёха"],
                      characterIDs: [ids["Мираз"]!, ids["Арддракар"]!])
try catalog.saveGroup(id: nil, nicknames: ["Алексей", "Алексей М."],
                      characterIDs: [ids["Арчибальд"]!, ids["Тристан"]!])
let first = catalog.groups[0]
let second = catalog.groups[1]
precondition(first.nicknames == ["Алексей", "Лёха"])
precondition(catalog.groups(for: " алексей ").map(\.id) == [first.id, second.id])
try catalog.saveGroup(id: first.id, nicknames: first.nicknames + ["Лёшич", "лёшич"], characterIDs: first.characterIDs)
try catalog.saveCharacter(id: ids["Мираз"], name: "Мираз II")
let restored = CharacterStore(url: path)
let group = restored.groups(for: "лёшич").first!
precondition(group.nicknames.count == 3)
precondition(Set(restored.characters(in: group).map(\.name)) == ["Арддракар", "Мираз II"])
try restored.deleteCharacter(ids["Арддракар"]!)
precondition(restored.groups[0].characterIDs == [ids["Мираз"]!])
try restored.deleteGroup(second.id)
precondition(restored.characters.count == 3 && restored.groups.count == 1)
try restored.clearCharacters()
precondition(restored.characters.isEmpty && restored.groups.first?.characterIDs.isEmpty == true)
precondition(restored.groups.first?.nicknames == group.nicknames)
try restored.clearGroups()
precondition(CharacterStore(url: path).groups.isEmpty)

let id = UUID(), other = UUID()
let dialogue = [
    SpeakerTurn(profileID: id, text: "Открываю дверь.", sourceName: "Следопыт"),
    SpeakerTurn(profileID: other, text: "Подожди.", sourceName: "Неизвестная персона 2"),
    SpeakerTurn(profileID: id, text: "Вижу свет.", sourceName: "Следопыт"),
    SpeakerTurn(profileID: nil, text: "Сюда.", sourceName: "Арчибальд")
]
let oldEntry = HistoryEntry(id: UUID(), date: Date(), text: "Прежняя запись", raw: nil, model: nil)
let vault = root.appendingPathComponent("Vault/Sessions", isDirectory: true)
try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
let entry = HistoryEntry(id: UUID(), date: Date(timeIntervalSince1970: 1_769_973_000),
                         text: "Текст", raw: nil, model: nil, speakerTurns: dialogue, partyName: "Проклятие Страда")
let report = MarkdownArchive.export([entry, oldEntry], to: vault)
precondition(report.saved == 2 && report.failed == 0)
let note = try MarkdownArchive.destination(for: entry, in: vault)
let dateFormat = DateFormatter()
dateFormat.locale = Locale(identifier: "en_US_POSIX")
precondition(note.deletingLastPathComponent().lastPathComponent == "Сессия 1")
precondition(note.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Проклятие Страда")
dateFormat.dateFormat = "dd-MM-yyyy-HH-mm-ss"
precondition(note.lastPathComponent == dateFormat.string(from: entry.date) + "-Проклятие Страда.md")
let markdown = try String(contentsOf: note, encoding: .utf8)
precondition(markdown.hasPrefix("---\nsession_id: \"\(entry.id.uuidString)\"\n"))
precondition(markdown.components(separatedBy: "### Следопыт · ID `\(id.uuidString)`").count == 3)
precondition(markdown.contains("### Неизвестная персона 2 · ID `\(other.uuidString)`"))
precondition(markdown.contains("Открываю дверь.") && markdown.contains("### Арчибальд\n\nСюда."))
let legacyMarkdown = MarkdownArchive.render(oldEntry)
precondition(legacyMarkdown.contains("Прежняя запись") && !legacyMarkdown.contains(" · ID "))
let manualEdit = markdown + "\nМоя правка в Obsidian"
try manualEdit.write(to: note, atomically: true, encoding: .utf8)
let retry = MarkdownArchive.export([entry], to: vault)
precondition(retry.saved == 0 && retry.existing == 1)
let editedNote = try String(contentsOf: note, encoding: .utf8)
precondition(editedNote == manualEdit)
let wrongDestination = MarkdownArchive.export([entry], to: root.appendingPathComponent("missing"))
precondition(wrongDestination.failed == 1 && wrongDestination.errorMessage != nil)

// Раздельный архив использует один ID и защищает оба файла от перезаписи.
let originalCopy = try Data(contentsOf: note)
let keep = MarkdownArchive.Options(includeSummary: true, keepBeforeAI: true)
let splitReport = MarkdownArchive.export([entry], to: vault, contents: [entry.id: .init(options: keep, summary: "Итоги партии")])
let processedNote = MarkdownArchive.enhancedURL(for: note)
let processedText = try String(contentsOf: processedNote, encoding: .utf8)
let untouched = try Data(contentsOf: note)
precondition(splitReport.saved == 1 && splitReport.existing == 1 && untouched == originalCopy)
precondition(processedText.contains("Итоги партии") && processedNote.lastPathComponent.hasSuffix(" (AI-enhanced).md"))
for (index, options) in [
    MarkdownArchive.Options(includeSummary: true),
    MarkdownArchive.Options(classifySpeech: true),
    MarkdownArchive.Options(includeSummary: true, classifySpeech: true),
    MarkdownArchive.Options(keepBeforeAI: true)
].enumerated() {
    let single = HistoryEntry(id: UUID(), date: entry.date.addingTimeInterval(Double(index + 1)),
                              text: "Отдельная запись", raw: nil, model: nil, partyName: entry.partyName)
    let report = MarkdownArchive.export([single], to: vault, contents: [single.id: .init(options: options)])
    let base = try MarkdownArchive.destination(for: single, in: vault)
    let files = FileManager.default
    precondition(report.saved == 1 && report.failed == 0)
    precondition(files.fileExists(atPath: base.path) == !options.usesAI)
    precondition(files.fileExists(atPath: MarkdownArchive.enhancedURL(for: base).path) == options.usesAI)
}
let collision = HistoryEntry(id: UUID(), date: entry.date, text: "Другая запись", raw: nil, model: nil, partyName: entry.partyName)
let collisionReport = MarkdownArchive.export([collision], to: vault)
precondition(collisionReport.saved == 1)
let collisionNote = try MarkdownArchive.destination(for: collision, in: vault)
precondition(note != collisionNote)
let legacy = vault.appendingPathComponent(MarkdownArchive.legacyFilename(id: oldEntry.id, date: oldEntry.date))
try legacyMarkdown.write(to: legacy, atomically: true, encoding: .utf8)
let legacyRetry = MarkdownArchive.export([oldEntry], to: vault)
precondition(legacyRetry.existing == 1 && legacyRetry.saved == 0)

// Повторное сохранение и позднее саммари используют прежний номер сессии.
let overviewOptions = MarkdownArchive.Options(includeSummary: true, campaignOverview: true)
let overviewURL = note.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Campaign_Plot_Overview.md")
precondition(!FileManager.default.fileExists(atPath: overviewURL.path))
let laterOverview = MarkdownArchive.export([collision], to: vault, contents: [collision.id: .init(options: overviewOptions, summary: "Дальше")])
precondition(laterOverview.failed == 0)
try "Моя заметка\n".write(to: overviewURL, atomically: true, encoding: .utf8)
for item in [collision, entry, entry] {
    let repeated = MarkdownArchive.export([item], to: vault, contents: [item.id: .init(options: overviewOptions)])
    precondition(repeated.failed == 0)
}
let overview = try String(contentsOf: overviewURL, encoding: .utf8)
precondition(overview.hasPrefix("Моя заметка\n") && overview.components(separatedBy: "![[").count == 3)
precondition(overview.range(of: "### Сессия 1\n")!.lowerBound < overview.range(of: "### Сессия 6\n")!.lowerBound)
precondition(overview.contains(processedNote.deletingPathExtension().lastPathComponent + "#Краткий анализ сессии]]"))
let noSummaryEntry = HistoryEntry(id: UUID(), date: entry.date, text: "Текст", raw: nil, model: nil, partyName: "Другая компания")
let missingSummary = MarkdownArchive.export([noSummaryEntry], to: vault, contents: [noSummaryEntry.id: .init(options: overviewOptions)])
let emptyOverview = try String(contentsOf: vault.appendingPathComponent("Другая компания/Campaign_Plot_Overview.md"), encoding: .utf8)
precondition(missingSummary.failed == 0 && !emptyOverview.contains("![["))
let firstSession = try MarkdownArchive.destination(for: noSummaryEntry, in: vault)
precondition(firstSession.deletingLastPathComponent().lastPathComponent == "Сессия 1")

// Старую заметку в папке даты находим по ID и оставляем по прежнему пути.
let historical = HistoryEntry(id: UUID(), date: entry.date, text: "Старая запись", raw: nil, model: nil, partyName: entry.partyName)
let oldDay = MarkdownArchive.dayFolder(for: historical.date, in: vault)
let oldFolder = oldDay.appendingPathComponent("Проклятие Страда")
try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: true)
let datedFile = oldFolder.appendingPathComponent(note.lastPathComponent)
let datedBody = MarkdownArchive.render(historical, content: .init(options: keep, summary: "Прежде"))
    .replacingOccurrences(of: "Краткий анализ сессии", with: "Краткий анализ партии")
try datedBody.write(to: datedFile, atomically: true, encoding: .utf8)
let existingDated = try MarkdownArchive.destination(for: historical, in: vault)
precondition(existingDated.path == datedFile.path)

// Компании сохраняют названия, ID и выбор при миграции из обоих форматов.
let defaultsName = "TableScribe-Campaigns-Test-\(UUID())"
let companyDefaults = UserDefaults(suiteName: defaultsName)!
defer { companyDefaults.removePersistentDomain(forName: defaultsName) }
companyDefaults.set(Data(#"{"links":["https://meet.example.invalid/j/10001","https://meet.example.invalid/j/10002"],"selectedID":"10002"}"#.utf8),
                    forKey: "partyLauncherPlaces")
precondition(CampaignCatalog.load(defaults: companyDefaults).selected?.name == "10002")
precondition(companyDefaults.object(forKey: "partyLauncherPlaces") == nil)
companyDefaults.removePersistentDomain(forName: defaultsName)
let selectedID = UUID()
let previous = """
{"meetings":[{"id":"\(selectedID)","name":"Пятничная компания","platform":"legacy","link":"https://meet.example.invalid/j/10003"}],"selectedID":"\(selectedID)"}
"""
companyDefaults.set(Data(previous.utf8), forKey: "partyMeetings")
var campaigns = CampaignCatalog.load(defaults: companyDefaults)
precondition(campaigns.selected?.name == "Пятничная компания" && campaigns.selected?.id == selectedID)
precondition(companyDefaults.object(forKey: "partyMeetings") == nil)
let persisted = String(decoding: companyDefaults.data(forKey: "tableScribeCampaigns")!, as: UTF8.self)
precondition(!persisted.contains("platform") && !persisted.contains("link"))
precondition(campaigns.selected?.lastDiscordChannelID == nil)
try CampaignCatalog.rememberDiscordChannel("ch2", for: selectedID, defaults: companyDefaults)
campaigns = CampaignCatalog.load(defaults: companyDefaults)
try campaigns.update(id: selectedID, name: "Пятничная хроника")
let newCampaign = try campaigns.update(id: nil, name: "  Новая компания  ")
campaigns.select(newCampaign)
try campaigns.save(defaults: companyDefaults)
campaigns = CampaignCatalog.load(defaults: companyDefaults)
precondition(campaigns.selected?.name == "Новая компания" && campaigns.selected?.id == newCampaign.id)
precondition(campaigns.campaigns.first?.name == "Пятничная хроника")
precondition(campaigns.campaigns.first?.lastDiscordChannelID == "ch2")
precondition(campaigns.selected?.lastDiscordChannelID == nil)
try CampaignCatalog.rememberDiscordChannel("ch3", for: newCampaign.id, defaults: companyDefaults)
campaigns = CampaignCatalog.load(defaults: companyDefaults)
precondition(campaigns.selected?.lastDiscordChannelID == "ch3")
precondition(campaigns.campaigns.first?.lastDiscordChannelID == "ch2")
campaigns.clear()
try campaigns.save(defaults: companyDefaults)
precondition(CampaignCatalog.load(defaults: companyDefaults).campaigns.isEmpty)
precondition(FileManager.default.fileExists(atPath: note.path))

// Проверка разметки Markdown с подсказками AI и безопасным исходным текстом.
let mixed = "открываю дверь кто там подождите какой бросок"
let rich = HistoryEntry(id: UUID(), date: Date(), text: mixed, raw: nil, model: nil,
                        speakerTurns: [.init(profileID: nil, text: mixed, sourceName: "Уилл", playerName: "Алексей")])
let utterances = [MarkdownArchiveAnalysis.Utterance(id: 0, text: mixed)]
let tagged = #"[{"id":0,"parts":[{"kind":"action","text":"Открываю дверь."},{"kind":"dialogue","text":"Кто там?"},{"kind":"outOfCharacter","text":"Подождите, какой бросок?"}]}]"#
let classified = MarkdownArchiveAnalysis.classifications(from: tagged, matching: utterances)
precondition(classified[0]?.count == 3)
precondition(MarkdownArchiveAnalysis.classifications(from: "[]", matching: utterances).isEmpty)
precondition(classified[0]?.map(\.text) == ["Открываю дверь.", "Кто там?", "Подождите, какой бросок?"])
for invalid in ["Там кто?", "Кто?", "Кто же там?", "Кто там там?", ""] {
    let rewritten = tagged.replacingOccurrences(of: "Кто там?", with: invalid)
    precondition(MarkdownArchiveAnalysis.classifications(from: rewritten, matching: utterances).isEmpty)
}
let legacyBounds = #"[{"id":0,"parts":[{"kind":"action","end":7}]}]"#
precondition(MarkdownArchiveAnalysis.classifications(from: legacyBounds, matching: utterances).isEmpty)
let nextTurn = MarkdownArchiveAnalysis.Utterance(id: 1, text: "ну уилл бросаю d20+5")
let nextAnswer = #"{"id":1,"parts":[{"kind":"outOfCharacter","text":"Ну, Уилл, бросаю d20+5."}]}"#
let partialBatch = "[" + String(legacyBounds.dropFirst().dropLast()) + "," + nextAnswer + "]"
let checkedBatch = MarkdownArchiveAnalysis.classifications(from: partialBatch, matching: utterances + [nextTurn])
precondition(checkedBatch.count == 1 && checkedBatch[1]?.first?.text == "Ну, Уилл, бросаю d20+5.")
let alteredRoll = partialBatch.replacingOccurrences(of: "d20+5", with: "d20-5")
precondition(MarkdownArchiveAnalysis.classifications(from: alteredRoll, matching: [nextTurn]).isEmpty)
let unknownKind = tagged.replacingOccurrences(of: "dialogue", with: "invented")
precondition(MarkdownArchiveAnalysis.classifications(from: unknownKind, matching: utterances).isEmpty)
let fenced = "<think>черновик</think>\n```json\n" + tagged + "\n```"
precondition(MarkdownArchiveAnalysis.classifications(from: fenced, matching: utterances) == classified)
let repeatedID = "[" + [tagged, tagged].map { String($0.dropFirst().dropLast()) }.joined(separator: ",") + "]"
precondition(MarkdownArchiveAnalysis.classifications(from: repeatedID, matching: utterances).isEmpty)
// A saved "no provider" selection must survive decoding. Older settings
// previously used the improvement provider for the archive.
var providerSettings = Settings()
let previousOptions = Data(#"{"includeOriginal":true,"batchSize":3,"speechPrompt":"old","partyPrompt":"custom"}"#.utf8)
let restoredOptions = try JSONDecoder().decode(MarkdownArchive.Options.self, from: previousOptions)
let rewrittenOptions = try JSONEncoder().encode(restoredOptions)
precondition(restoredOptions.includeOriginal && restoredOptions.batchSize == 3)
precondition(!String(decoding: rewrittenOptions, as: UTF8.self).contains("Prompt"))
let oldProvider = providerSettings.providers[0].id
providerSettings.archiveProviderSelection.id = nil
let encodedSettings = try JSONEncoder().encode(providerSettings)
let decodedWithoutArchiveProfile = try JSONDecoder().decode(Settings.self, from: encodedSettings)
precondition(decodedWithoutArchiveProfile.archiveProvider == nil)
var legacySettings = try JSONSerialization.jsonObject(with: encodedSettings) as! [String: Any]
legacySettings["improveProviderID"] = oldProvider.uuidString
legacySettings["promptSummary"] = "Настроенное саммари аудио"
let existingSelectionData = try JSONSerialization.data(withJSONObject: legacySettings)
let existingSelection = try JSONDecoder().decode(Settings.self, from: existingSelectionData)
precondition(existingSelection.archiveProvider == nil)
legacySettings.removeValue(forKey: "archiveProviderSelection")
let legacyData = try JSONSerialization.data(withJSONObject: legacySettings)
let migratedSettings = try JSONDecoder().decode(Settings.self, from: legacyData)
precondition(migratedSettings.archiveProvider?.id == oldProvider)

let subscription = AIProvider(name: "ChatGPT", kind: .chatgpt,
                              providerID: "test-account", model: "test-model", baseURL: "")
providerSettings.providers.append(subscription)
providerSettings.archiveProviderSelection.id = subscription.id
providerSettings.markdownOptions.includeSummary = true
precondition(providerSettings.archiveProvider?.kind == .chatgpt)

// Only an active archive selection protects a profile from deletion.
var providerRemoval = migratedSettings
let deepSeekID = providerRemoval.archiveProvider!.id
providerRemoval.markdownOptions.includeSummary = true
precondition(providerRemoval.providerUses(deepSeekID) == ["Анализ сессии"])
precondition(providerRemoval.removeUnusedProviders([deepSeekID]).isEmpty)

providerRemoval.markdownOptions.includeSummary = false
providerRemoval.markdownOptions.classifySpeech = true
precondition(providerRemoval.removeUnusedProviders([deepSeekID]).isEmpty)
providerRemoval.markdownOptions.classifySpeech = false
precondition(providerRemoval.removeUnusedProviders([deepSeekID]) == [deepSeekID])
precondition(providerRemoval.archiveProviderSelection.id == nil)

providerRemoval = migratedSettings
providerRemoval.providers.append(subscription)
providerRemoval.archiveProviderSelection.id = subscription.id
providerRemoval.markdownOptions.includeSummary = true
precondition(providerRemoval.removeUnusedProviders([deepSeekID, subscription.id]) == [deepSeekID])
precondition(providerRemoval.archiveProvider?.id == subscription.id)

var streamed = ChatGPTResponseEvents()
let streamOpening = try streamed.consume(#"data: {"type":"response.output_text.delta","delta":"Партия "}"#)
let streamContent = try streamed.consume(#"data: {"type":"response.output_text.delta","delta":"началась."}"#)
let streamResult = try streamed.consume(#"data: {"type":"response.completed"}"#)
precondition(streamOpening == nil && streamContent == nil && streamResult == "Партия началась.")

let options = MarkdownArchive.Options(includePlayer: true, includeSummary: true, classifySpeech: true)
let enhanced = MarkdownArchive.render(rich, content: .init(options: options, summary: "Партия в таверне.", classifications: classified))
precondition(enhanced.contains("### Уилл (Алексей)"))
precondition(enhanced.range(of: "## Краткий анализ сессии")!.lowerBound < enhanced.range(of: "## Реплики")!.lowerBound)
for label in ["Действие персонажа", "Речь персонажа", "Внеигровое общение"] {
    precondition(enhanced.contains("**\(label):**"))
}
let fallback = MarkdownArchive.render(rich, content: .init(options: options))
precondition(fallback.contains(mixed) && !fallback.contains("**Игрок сказал:**"))
precondition(!MarkdownArchive.render(rich).contains("Алексей"))
precondition(!enhanced.contains("**Игрок сказал:**"))
let legacyOptions = try JSONDecoder().decode(MarkdownArchive.Options.self, from: Data(
    #"{ "includePlayer": true, "includeSummary": true, "classifySpeech": true, "includeOriginal": true }"#.utf8))
precondition(legacyOptions.batchSize == 20 && legacyOptions.classifySpeech && legacyOptions.includeOriginal)
let originalText = "  Открываю  дверь.\n\n**Кто там?**  "
let originalEntry = HistoryEntry(id: UUID(), date: Date(), text: originalText, raw: nil, model: nil,
                                 speakerTurns: [.init(profileID: nil, text: originalText, sourceName: "Уилл")])
let twoParts: [MarkdownArchive.Content.Part] = [.init(kind: .action, text: "Открываю  дверь."),
                                                .init(kind: .dialogue, text: "**Кто там?**")]
precondition(MarkdownArchiveAnalysis.finalMarkdown("<think>черновик</think>\n```md\n### События\n```") == "### События")
precondition(MarkdownArchiveAnalysis.finalMarkdown("<think>обрыв") == nil)
let richSummary = "## События\n\n- Уилл **открыл дверь**."
let originalContent = MarkdownArchive.Content(options: legacyOptions, summary: richSummary,
                                               classifications: [0: twoParts])
let originalMarkdown = MarkdownArchive.render(originalEntry, content: originalContent)
precondition(originalMarkdown.contains("### События\n\n- Уилл **открыл дверь**."))
precondition(originalMarkdown.contains("**Оригинал**\n\n>   Открываю  дверь.\n> \n> "))
precondition(!MarkdownArchive.renderTurn(originalText, parts: twoParts, includeOriginal: false).contains("**Оригинал**"))
precondition(!MarkdownArchive.renderTurn(twoParts[0].text, parts: [twoParts[0]], includeOriginal: true).contains("**Оригинал**"))
let oneTurnContent = MarkdownArchive.Content(options: legacyOptions, classifications: [0: checkedBatch[1]!])
let oneTurnEntry = HistoryEntry(id: UUID(), date: Date(), text: nextTurn.text, raw: nil, model: nil,
                                speakerTurns: [.init(profileID: nil, text: nextTurn.text, sourceName: "Алексей")])
let formattedMarkdown = MarkdownArchive.render(oneTurnEntry, content: oneTurnContent)
precondition(formattedMarkdown.contains("**Внеигровое общение:** Ну, Уилл, бросаю d20"))
precondition(formattedMarkdown.contains("**Оригинал**"))
let exchanges: [MarkdownArchiveAnalysis.Utterance] = [
    .init(id: 0, text: "Фразы 1.", speaker: "А"),
    .init(id: 1, text: "Фразы 2.", speaker: "Б"),
    .init(id: 2, text: "Фразы 3.", speaker: "А")
]
precondition(MarkdownArchiveAnalysis.batches(exchanges, size: 2).map { $0.map(\.id) } == [[0, 1], [2]])
precondition(MarkdownArchiveAnalysis.batches(exchanges, size: 1).map { $0.map(\.id) } == [[0], [1], [2]])

// Возраст и количество ранее сохранённых записей не ограничивают локальный архив.
let local = (0..<105).map { index in
    HistoryEntry(id: UUID(), date: Date(timeIntervalSince1970: Double(index)), text: "Старая сессия", raw: nil, model: nil)
}
let encoder = JSONEncoder()
encoder.dateEncodingStrategy = .iso8601
try encoder.encode(local).write(to: Paths.history, options: .atomic)
var archiveSettings = SettingsStore.load()
archiveSettings.historyEnabled = true
archiveSettings.historyArchiveFolder = vault.path
archiveSettings.markdownOptions = keep
archiveSettings.archiveProviderSelection.id = nil
SettingsStore.save(archiveSettings)
HistoryStore.shared.load()
HistoryStore.shared.add(text: "Новая сессия", raw: nil, model: nil)
var archiveFinished = false
precondition(HistoryStore.shared.finishPendingArchive { archiveFinished = true })
let deadline = Date().addingTimeInterval(3)
while !archiveFinished && Date() < deadline {
    try await Task.sleep(for: .milliseconds(30))
}
precondition(archiveFinished && HistoryStore.shared.archiveReport?.saved == 1)
HistoryStore.shared.load()
precondition(HistoryStore.shared.entries.count == 106 && Set(local.map(\.id)).isSubset(of: Set(HistoryStore.shared.entries.map(\.id))))
let newEntry = HistoryStore.shared.entries.first!
let newNote = try MarkdownArchive.destination(for: newEntry, in: vault)
precondition(newNote.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "Без компании")
precondition(FileManager.default.fileExists(atPath: newNote.path))
precondition(!FileManager.default.fileExists(atPath: MarkdownArchive.enhancedURL(for: newNote).path))
archiveSettings.historyEnabled = false
archiveSettings.historyArchiveFolder = nil
SettingsStore.save(archiveSettings)
HistoryStore.shared.add(text: "Без локального сохранения", raw: nil, model: nil)
precondition(HistoryStore.shared.entries.count == 106)
print("OK: миграция встреч, Markdown с разметкой и без AI, сохранение прежних записей и правок Obsidian")

// Запись партии и заметка используют один ID. Черновик сравнения не пишет в архив.
let partyRoot = root.appendingPathComponent("PartyAudio", isDirectory: true)
let partyPCM = Data(repeating: 42, count: 650_000)
let party = PartyRecording(id: UUID(), date: Date(), frames: UInt64(partyPCM.count / 2))
try FileManager.default.createDirectory(at: party.folder(in: partyRoot), withIntermediateDirectories: true)
try PCM16Wave.wav(pcm: partyPCM).write(to: party.audio(in: partyRoot))
try JSONEncoder().encode(party).write(to: party.folder(in: partyRoot).appendingPathComponent("session.json"))
let storedParties = try PartyRecordings.list(in: partyRoot)
precondition(storedParties == [party])
let initialNote = try PartyNote.load(for: party, from: vault)
precondition(initialNote == nil)
let refreshed = HistoryEntry(id: party.id, date: party.date, text: "Новая расшифровка", raw: nil, model: nil,
                             speakerTurns: [SpeakerTurn(profileID: other, text: "Первая реплика.", sourceName: "Неизвестная персона 2")])
try PartyNote.publish(entry: refreshed, party: party, folder: vault, original: nil)
let firstPartyNote = try PartyNote.load(for: party, from: vault)!
precondition(firstPartyNote.text.contains(party.id.uuidString) && firstPartyNote.text.contains(other.uuidString))
let renamedPartyNote = vault.appendingPathComponent("Переименованная сессия.md")
try FileManager.default.moveItem(at: firstPartyNote.url, to: renamedPartyNote)
let originalPartyNote = try PartyNote.load(for: party, from: vault)!
precondition(originalPartyNote.url.resolvingSymlinksInPath().path == renamedPartyNote.resolvingSymlinksInPath().path)
try (originalPartyNote.text + "\nСвежая правка в Obsidian").write(to: renamedPartyNote, atomically: true, encoding: .utf8)
do {
    try PartyNote.publish(entry: refreshed, party: party, folder: vault, original: originalPartyNote)
    preconditionFailure("Изменения после открытия сравнения должны блокировать сохранение")
} catch PartyAnalysisError.archiveConflict {}
let latestPartyNote = try PartyNote.load(for: party, from: vault)!
precondition(latestPartyNote.text.contains("Свежая правка"))
try PartyNote.publish(entry: refreshed, party: party, folder: vault, original: latestPartyNote)
let savedPartyNote = try PartyNote.load(for: party, from: vault)!
precondition(savedPartyNote.url.resolvingSymlinksInPath().path == renamedPartyNote.resolvingSymlinksInPath().path && !savedPartyNote.text.contains("Свежая правка"))

try testDiscordRecognition(in: root)
try testDiscordSetup()
try await testStartupChecks()

try await testChronicle(in: root)
try await testSessionAnalysis(in: root)
