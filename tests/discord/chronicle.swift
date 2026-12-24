import Foundation
import SQLite3

func testChronicle(in root: URL) async throws {
    try await testChronicleProfiles()
    testChronicleSources()
    let files = FileManager.default
    let vault = root.appendingPathComponent("chronicle-fixture", isDirectory: true)
    try files.createDirectory(at: vault, withIntermediateDirectories: true)
    var catalog = CampaignCatalog()
    let current = try catalog.update(id: nil, name: "Хранители")
    let neighbor = try catalog.update(id: nil, name: "Другая компания")
    let scope = try CampaignChronicle.Scope(campaign: current, catalog: catalog, archive: vault.path)
    let otherScope = try CampaignChronicle.Scope(campaign: neighbor, catalog: catalog, archive: vault.path)
    let oldID = UUID(), newID = UUID()
    func note(id: UUID, date: String, owner: UUID?, summary: String?, text: String) -> String {
        """
        ---
        session_id: "\(id)"
        recorded_at: \(date)
        \(owner.map { "campaign_id: \($0)" } ?? "")
        ---
        \(summary.map { "## Краткий анализ сессии\n\n" + $0 + "\n" } ?? "")
        ## Реплики

        ### Гейммастер · ID fixture

        \(text)
        """
    }
    func save(_ scope: CampaignChronicle.Scope, _ number: Int, _ name: String, _ text: String) throws -> URL {
        let folder = scope.directory.appendingPathComponent("Сессия \(number)", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }
    let old = try save(scope, 1, "original.md", note(id: oldID, date: "2026-12-01T10:00:00Z", owner: nil,
                                                    summary: nil, text: "Вельмар у северных ворот.\n\n### Игрок · ID player\n\nВельмар передал письмо."))
    let enhanced = MarkdownArchive.enhancedURL(for: old)
    try note(id: oldID, date: "2026-12-01T10:00:00Z", owner: current.id,
             summary: "Вельмар ждёт у мельницы.", text: "Обработано.").write(to: enhanced, atomically: true, encoding: .utf8)
    let recent = try save(scope, 2, "recent.md", note(id: newID, date: "2026-12-18T10:00:00Z", owner: current.id,
                                                    summary: nil, text: "Записано новое событие."))
    let foreign = try save(otherScope, 1, "foreign.md", note(id: UUID(), date: "2026-12-18T10:00:00Z", owner: neighbor.id,
                                                    summary: nil, text: "SECRET_OTHER_CAMPAIGN"))
    try files.createSymbolicLink(at: scope.directory.appendingPathComponent("Сессия 3"), withDestinationURL: foreign.deletingLastPathComponent())
    try files.createSymbolicLink(at: recent.deletingLastPathComponent().appendingPathComponent("external.md"), withDestinationURL: foreign)
    try "SECRET_UNRELATED_NOTE".write(to: scope.directory.appendingPathComponent("Campaign_Plot_Overview.md"), atomically: true, encoding: .utf8)
    let sessions = try CampaignChronicle.load(scope)
    precondition(sessions.map(\.id) == [newID, oldID])
    precondition(sessions[0].summary.isEmpty && sessions[1].summary.contains("мельницы"))
    precondition(sessions[1].file.resolvingSymlinksInPath().path == enhanced.resolvingSymlinksInPath().path, "Unexpected file: \(sessions[1].file.path) expected \(enhanced.path)")
    precondition(sessions[1].fragments[0].text.contains("северных"), "Unexpected fragment: \(sessions[1].fragments[0].text)")
    let sourceList = CampaignChronicle.sources(for: sessions, campaignID: current.id)
    precondition(sourceList.map(\.text) == ["Вельмар у северных ворот.", "Вельмар передал письмо.", "Записано новое событие."])
    precondition(sourceList.allSatisfy { $0.campaignID == current.id })
    let onlySummary = CampaignChronicle.Session(id: oldID, number: 1, date: sessions[1].date,
        summary: sessions[1].summary, file: enhanced, fragments: [])
    precondition(CampaignChronicle.sources(for: [onlySummary], campaignID: current.id).isEmpty)
    let noDialogue = try await ChronicleAgent.answer(question: "Где Вельмар?", scope: scope,
        sessions: [onlySummary], provider: .openCodeDefault(), check: {})
    precondition(noDialogue.isEmpty)
    let dialogue = try ChronicleSearch(question: "Где мельница?", sessions: sessions, scope: scope, check: {})
    let summaryMatch = try await dialogue.call("chronicle_search", arguments: ["terms": ["мельниц"]])
    let summaryResult = try ChronicleSearch.object(summaryMatch)
    precondition(summaryResult["total"] as? Int == 0)
    precondition(summaryResult["suggestedSessions"] as? [Int] == [1] && !summaryMatch.contains("мельницы"))
    let otherSession = try await dialogue.call("chronicle_search", arguments: ["terms": ["мельниц"], "session": 2])
    let otherResult = try ChronicleSearch.object(otherSession)
    precondition(otherResult["suggestedSessions"] == nil)
    let hintMetrics = await dialogue.metrics
    precondition(hintMetrics.fragments == 0)
    do {
        _ = try await dialogue.validate(#"{"status":"found","facts":[{"text":"Мельница","sources":["s1"]}]}"#)
        preconditionFailure("A session hint cannot verify a fact")
    } catch CampaignChronicle.Failure.invalidSource {}
    try await testChronicleIndex(scope, sessions: sessions, root: root)
    try await testChronicleRepair(scope: scope, sessions: sessions)
    try await testChronicleLimit(scope: scope, sessions: sessions)
    _ = try await dialogue.call("chronicle_search", arguments: ["terms": ["письмо"]])
    let context = try await dialogue.call("chronicle_read", arguments: ["ids": ["s2"]])
    precondition(context.contains("северных") && !context.contains("мельницы"))
    let checked = try CampaignChronicle.validate(sessions[1], in: scope)
    precondition(checked.resolvingSymlinksInPath().path == enhanced.resolvingSymlinksInPath().path)
    let search = try ChronicleSearch(question: "Где Вельмар?", sessions: sessions, scope: scope, check: {})
    var calls = 0
    let result = try await ChronicleAgent.runSteps(search: search) { _, payload in
        calls += 1
        precondition(payload.contains("Где Вельмар?"))
        precondition(!payload.contains("SECRET_") && !payload.contains(neighbor.id.uuidString) && !payload.contains(vault.path))
        if calls == 1 {
            precondition(!payload.contains("мельницы"))
            return #"{"tool":"chronicle_search","arguments":{"terms":["вельмар","Velmar"]}}"#
        }
        precondition(payload.contains("письмо") && !payload.contains("мельницы") && !payload.contains("новое событие"))
        if calls == 2 { return #"{"status":"found","facts":[{"text":"Ошибка","sources":["s3"]}]}"# }
        return #"{"status":"found","facts":[{"text":"У ворот.","sources":["s1","s1"]},{"text":"Передал письмо.","sources":["s2"]}]}"#
    }
    precondition(calls == 3 && result.facts.count == 2 && result.sources.count == 2)
    for invalid in ["Неподтверждённый факт.", #"{"status":"found","facts":[]}"#,
                    #"{"status":"found","facts":[{"text":"Факт","sources":["s3"]}]}"#,
                    #"{"status":"found","facts":[{"text":"Факт","sources":["s1","s999"]}]}"#,
                    #"{"status":"found","facts":[{"text":"Факт","sources":[]}]}"#] {
        do { _ = try await search.validate(invalid); preconditionFailure("Accepted invalid answer") }
        catch let failure as CampaignChronicle.Failure {
            precondition(failure == (invalid.contains("sources") ? .invalidSource : .invalidAnswer))
        }
    }
    let missing = try await search.validate(#"{"status":"not_found","facts":[]}"#)
    precondition(missing.answer.isEmpty)
    let many: [CampaignChronicle.Session] = (1...100).reversed().map { n in
        let dialogue: [CampaignChronicle.Fragment] = [
            .init(speaker: "Gnom", text: n == 1 ? "I cannot let go of my broken spear." : "Filler \(n)"),
            .init(speaker: "GM", text: n == 1 ? "Take the sword." : "Filler \(n)"),
            .init(speaker: "GM", text: n == 100 ? "Archibald and Cornelia took a long rest." : "Filler \(n)")
        ]
        return .init(id: UUID(), number: n, date: Date(), summary: "", file: recent, fragments: dialogue)
    }
    let ranking = try ChronicleSearch(question: "Гном и меч", sessions: many, scope: scope, check: {})
    let ranked = try await ranking.call("chronicle_search", arguments: ["terms": ["Gnom", "sword"]])
    let rankedSources = try ChronicleSearch.object(ranked)["sources"] as! [ChronicleSearch.Object]
    precondition(rankedSources.first?["id"] as? String == "s2" && rankedSources.count == 10)
    let restricted = try ChronicleSearch(question: "Где меч?", sessions: many, scope: scope, check: { throw CancellationError() })
    do { _ = try await restricted.call("chronicle_search", arguments: ["terms": ["sword"]]); preconditionFailure("Replaced scope") }
    catch is CancellationError {}
    let archive = try ChronicleSearch(question: "Почему гном не взял меч?", sessions: many, scope: scope, check: {})
    do { _ = try await archive.validate(#"{"status":"not_found","facts":[]}"#); preconditionFailure("No search") }
    catch CampaignChronicle.Failure.invalidAnswer {}
    let match = try await archive.call("chronicle_search", arguments: ["terms": ["меч", "SWORD"]])
    precondition(match.contains("Take the sword") && !match.contains("Filler") && !match.contains("spear"))
    let scene = try await archive.call("chronicle_read", arguments: ["ids": ["s2"]])
    precondition(scene.contains("broken spear") && !scene.contains("Filler 2"))
    let latest = try await archive.call("chronicle_search", arguments: ["terms": ["отдых", "long rest"], "session": 100])
    precondition(latest.contains("Archibald") && !latest.contains("Filler"))
    let stats = await archive.metrics
    precondition(stats.calls == 3 && stats.fragments == 4 && stats.bytes < 4000)
    for (name, args) in [("chronicle_read", ["ids": ["s4"]]), ("shell", ["command": ["ls"]])] {
        do { _ = try await archive.call(name, arguments: args); preconditionFailure("Unscoped tool") }
        catch CampaignChronicle.Failure.invalidTool {}
    }
    let broad = try await archive.call("chronicle_search", arguments: ["terms": ["Filler"]])
    precondition(broad.contains("nextOffset"))
    do { _ = try await archive.validate(#"{"status":"not_found","facts":[]}"#); preconditionFailure("Incomplete search") }
    catch CampaignChronicle.Failure.limit {}
    for _ in 0..<4 { _ = try await archive.call("chronicle_search", arguments: ["terms": ["missing"]]) }
    do { _ = try await archive.call("chronicle_search", arguments: ["terms": ["missing"]]); preconditionFailure("Unbounded search") }
    catch CampaignChronicle.Failure.limit {}

    var conversation = ChronicleConversation()
    let first = conversation.begin(draft: "Повтор")!
    conversation.finish(first.id, result: .failure(CampaignChronicle.Failure.invalidAnswer))
    let second = conversation.begin(draft: "Повтор")!
    conversation.finish(second.id, result: .success(result))
    let retry = conversation.begin(draft: "Черновик", retry: first.exchange.id)!
    precondition(conversation.messages.count == 2 && conversation.messages[0].error == nil)
    precondition(conversation.begin(draft: "Ещё") == nil && conversation.cancel() == nil)
    precondition(conversation.messages[0].error != nil && conversation.messages[1].answer == result)
    let next = conversation.begin(draft: "", retry: first.exchange.id)!
    conversation.finish(retry.id, result: .success(missing.answer))
    precondition(conversation.active?.id == next.id)
    conversation.finish(next.id, result: .success(result))
    precondition(conversation.messages.map(\.id) == [first.exchange.id, second.exchange.id])
    precondition(conversation.messages[0].answer == result && !conversation.scrollOnCompletion)

    if ProcessInfo.processInfo.environment["TABLESCRIBE_CODEX_MOCK"] == "1" {
        _ = try await CodexChronicle.probe(model: "gpt-5.4")
        let local = try ChronicleSearch(question: "Меч?", sessions: many, scope: scope, nativeFiles: true, check: {})
        let answer = try await CodexChronicle.execute(url: CodexChronicle.executable(), model: "gpt-5.4", token: "dummy",
                                                       search: local, endpoint: "http://127.0.0.1:60177/v1")
        precondition(answer.sources.first?.id == "s1:2-2")
    }
    if ProcessInfo.processInfo.environment["TABLESCRIBE_OPENCODE_MOCK"] == "1" {
        defer { OpenCodeProvider.stop() }
        let provider = AIProvider(name: "Fixture", kind: .opencode, providerID: "mock", model: "local", baseURL: "")
        for _ in 0..<20 {
            let models = try await OpenCodeProvider.models()
            if models.contains(where: { $0.id == "local" && $0.providerID == "mock" }) { break }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        let answer = try await ChronicleAgent.answer(question: "Меч?", scope: scope, sessions: many,
                                                      provider: provider, check: {})
        precondition(answer.sources.first?.id == "s2")
    }
    var collision = catalog
    _ = try collision.update(id: nil, name: "ХРАНИТЕЛИ")
    do { _ = try CampaignChronicle.Scope(campaign: current, catalog: collision, archive: vault.path); preconditionFailure("Collision") }
    catch CampaignChronicle.Failure.ambiguous {}
    // Hard links are rejected as well; no foreign note may become evidence.
    let hard = recent.deletingLastPathComponent().appendingPathComponent("hard.md")
    try files.linkItem(at: foreign, to: hard)
    do { _ = try CampaignChronicle.load(scope); preconditionFailure("Hardlink") }
    catch CampaignChronicle.Failure.invalidNote {}
    try files.removeItem(at: hard)
    let copied = try save(scope, 4, "foreign.md", note(id: UUID(), date: "2026-12-18T10:00:00Z", owner: neighbor.id,
                                                       summary: nil, text: "SECRET_OTHER_CAMPAIGN"))
    do { _ = try CampaignChronicle.load(scope); preconditionFailure("Foreign campaign") }
    catch CampaignChronicle.Failure.ambiguous {}
    try files.removeItem(at: copied)
    var newCatalog = CampaignCatalog()
    let newOwner = try newCatalog.update(id: nil, name: current.name)
    let replaced = try CampaignChronicle.Scope(campaign: newOwner, catalog: newCatalog, archive: vault.path)
    do { _ = try CampaignChronicle.load(replaced); preconditionFailure("Directory reuse") }
    catch CampaignChronicle.Failure.ambiguous {}
    let rendered = MarkdownArchive.render(HistoryEntry(id: UUID(), date: Date(), text: "Текст", raw: nil, model: nil,
                                                         partyName: current.name, campaignID: current.id))
    precondition(rendered.contains("campaign_id: \(current.id.uuidString)"))
    print("OK: хроника, изоляция кампаний, поиск по 100 сессиям, источники и повтор в одном блоке")
}

@MainActor
private func testChronicleProfiles() async throws {
    let chat = AIProvider(name: "ChatGPT", kind: .chatgpt, providerID: "test", model: "test", baseURL: "")
    let other = AIProvider.openCodeDefault()
    var settings = Settings()
    settings.providers = [chat, other]
    settings.archiveProviderSelection.id = chat.id
    let encoder = JSONEncoder()
    let decoder = JSONDecoder()
    var legacy = try JSONSerialization.jsonObject(with: encoder.encode(settings)) as! [String: Any]
    legacy.removeValue(forKey: "chronicleSelection")
    let migrated = try decoder.decode(Settings.self, from: JSONSerialization.data(withJSONObject: legacy))
    precondition(migrated.chronicleSelection == .session && migrated.chronicleProvider == chat)
    settings.chronicleSelection = .profile(other.id)
    precondition(settings.removeUnusedProviders([other.id]).isEmpty && settings.providerUses(other.id) == ["Летописец"])
    let saved = try decoder.decode(Settings.self, from: encoder.encode(settings))
    precondition(saved.chronicleProvider == other && saved.archiveProvider == chat)
    settings.providers = [chat]
    let removed = try decoder.decode(Settings.self, from: encoder.encode(settings))
    precondition(removed.chronicleSelection == .disabled && removed.chronicleProvider == nil)
    var checks = 0, separate = 0, probes = 0
    let session = AIProviderConnection(verify: { _ in checks += 1 })
    let search = ChronicleConnection(session: session, verify: { _ in separate += 1 }, verifyCodex: { _ in
        probes += 1
        if probes == 1 { throw CampaignChronicle.Failure.agent }
        return CodexChronicle.Reasoning(model: chat.model, result: ["data": [[
            "model": chat.model, "defaultReasoningEffort": "low",
            "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "high"]]
        ] as ChronicleSearch.Object]])
    })
    let task = session.check(chat)
    search.configure(chat)
    await task?.value
    for _ in 0..<100 where search.status == .checking { await Task.yield() }
    precondition(session.status == .available && search.status.failed && checks == 1 && separate == 0)
    search.retry()
    for _ in 0..<100 where search.status == .checking { await Task.yield() }
    precondition(search.status == .available && checks == 2 && probes == 2)
    precondition(search.effort == "low")
    search.chooseEffort("high")
    search.configure(nil)
    precondition(search.effort == nil && search.reasoning == nil)
    search.configure(chat)
    for _ in 0..<100 where search.status == .checking { await Task.yield() }
    precondition(search.effort == "high")
    search.chooseEffort(nil)
    precondition(search.effort == "low")
    search.configure(other)
    for _ in 0..<100 where search.status == .checking { await Task.yield() }
    let revision = search.revision
    session.retry()
    for _ in 0..<100 where session.status == .checking { await Task.yield() }
    precondition(search.provider == other && search.status == .available && search.revision == revision && separate == 1)
    search.configure(nil)
    precondition(search.status == .idle && search.provider == nil && session.provider == chat)

    let diagnostics = ChronicleDiagnostics()
    let a = UUID(), b = UUID()
    diagnostics.begin(a, kind: .chatgpt)
    diagnostics.finish(a, result: .failure(CancellationError()))
    precondition(diagnostics.last?.outcome == .cancelled)
    diagnostics.begin(b, kind: .opencode)
    diagnostics.update(b, sessions: 100, metrics: .init(calls: 2, bytes: 1900, fragments: 6))
    diagnostics.finish(a, result: .failure(CampaignChronicle.Failure.limit))
    precondition(diagnostics.last?.outcome == .searching)
    diagnostics.finish(b, result: .success(.init(facts: [])))
    diagnostics.update(b, sessions: 999)
    precondition(diagnostics.last?.outcome == .missing && diagnostics.last?.duration != nil)
    precondition(diagnostics.last?.metrics.bytes == 1900 && diagnostics.last?.sessions == 100)
    let outcomes: [(CampaignChronicle.Failure, ChronicleDiagnostics.Outcome)] = [
        (.invalidAnswer, .invalidAnswer), (.invalidSource, .invalidSource), (.invalidTool, .invalidTool),
        (.provider, .provider), (.agent, .agent)
    ]
    for (failure, outcome) in outcomes {
        diagnostics.begin(b, kind: .chatgpt)
        diagnostics.finish(b, result: .failure(failure))
        precondition(diagnostics.last?.outcome == outcome)
    }
    print("OK: отдельный профиль Летописца, проверка Codex и диагностика последней попытки")
}

private func testChronicleSources() {
    let owner = UUID(), answerA = UUID(), answerB = UUID()
    let date = Date()
    func source(_ id: String, _ session: Int) -> CampaignChronicle.Source {
        .init(id: id, campaignID: owner, session: session, date: date, speaker: "ГМ", text: "Реплика \(id)")
    }
    let sources = [source("s1", 1), source("s2", 2), source("s3", 1)]
    var browser = ChronicleSourceBrowser()
    precondition(browser.expanded.isEmpty && browser.selection == nil)
    browser.toggle(answerA)
    precondition(browser.expanded == [answerA])
    let first = ChronicleSourceBrowser.Link(exchangeID: answerA, sourceID: "s1", location: .fact(2))
    browser.open(first, sources: sources)
    precondition(browser.selection?.source == sources[0] && browser.selection?.canGoBack == false)
    browser.move(-1)
    browser.move(Int.max)
    precondition(browser.selection?.index == 0)
    browser.move(1)
    browser.move(1)
    browser.move(1)
    precondition(browser.selection?.source == sources[2] && browser.selection?.canGoForward == false)
    precondition(browser.dismiss() && browser.returnedLink == first && browser.expanded == [answerA])
    precondition(!browser.dismiss())
    let second = ChronicleSourceBrowser.Link(exchangeID: answerB, sourceID: "s1", location: .list)
    browser.open(second, sources: [source("s1", 3)])
    precondition(browser.selection?.source.session == 3 && browser.selection?.origin == second)
    precondition(browser.dismiss() && browser.returnedLink == second && !browser.expanded.contains(answerB))
    browser.toggle(answerA)
    precondition(browser.expanded.isEmpty)
    let invalid = ChronicleSourceBrowser.Link(exchangeID: answerA, sourceID: "unknown", location: .list)
    browser.open(invalid, sources: sources)
    precondition(browser.selection == nil)
    let groups = ChronicleSourceBrowser.groups(sources)
    precondition(groups.map(\.id.session) == [1, 2])
    precondition(groups[0].sources.map(\.number) == [1, 3] && groups[1].sources.map(\.number) == [2])
    print("OK: свёрнутые источники отдельно у каждого ответа, навигация, группировка и возврат к исходной ссылке")
}

@MainActor
func testSessionAnalysis(in root: URL) async throws {
    let vault = root.appendingPathComponent("analysis-vault", isDirectory: true)
    let checkpoints = root.appendingPathComponent("analysis-checkpoints", isDirectory: true)
    try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
    var catalog = CampaignCatalog()
    let campaign = try catalog.update(id: nil, name: "Анализ")
    let scope = try CampaignChronicle.Scope(campaign: campaign, catalog: catalog, archive: vault.path)
    let speaker = UUID()
    let entry = HistoryEntry(id: UUID(), date: Date(), text: "Три реплики", raw: nil, model: nil,
        speakerTurns: [.init(profileID: speaker, text: "Атакую d20+5.", sourceName: "Герой"),
                       .init(profileID: nil, text: "Да.", sourceName: "ГМ"),
                       .init(profileID: nil, text: "1. Открываю [дверь].", sourceName: "Герой")],
        partyName: campaign.name, campaignID: campaign.id)
    let base = try MarkdownArchive.destination(for: entry, in: vault)
    let report = MarkdownArchive.export([entry], to: vault)
    precondition(report.saved == 1)
    let raw = try Data(contentsOf: base)
    let session = try CampaignChronicle.load(scope).first!
    var input = try SessionAnalysis.Input(session: session, scope: scope, checkpointDirectory: checkpoints)
    precondition(input.status.total == 3 && input.status.completed == 0)
    precondition(input.entry.speakerTurns?.map(\.text) == entry.speakerTurns?.map(\.text))
    precondition(input.entry.speakerTurns?.first?.profileID == speaker)
    let options = MarkdownArchive.Options(includeSummary: true, classifySpeech: true, includeOriginal: true)
    var settings = Settings()
    let provider = AIProvider(name: "Fixture", kind: .openai, providerID: "", model: "fake", baseURL: "https://example.com/v1")
    settings.providers = [provider]
    settings.archiveProviderSelection.id = provider.id
    settings.markdownOptions = options
    var sent: [[Int]] = [], summaryCalls = 0, progressWrites = 0
    let first = await withCheckedContinuation { continuation in
        MarkdownArchiveAnalysis.prepare(input.entry, settings: settings, progress: { content in
            progressWrites += 1
            input.checkpoint.attempted = true
            input.checkpoint.summary = content.summary
            input.checkpoint.classifications = content.classifications
            input.checkpoint.needsPublication = true
            try! input.persist(in: checkpoints)
        }, request: { _, prompt, text, completion in
            DispatchQueue.main.async {
                if prompt == MarkdownArchiveAnalysis.speechPrompt {
                    let turns = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [[String: Any]]
                    let ids = turns.map { $0["id"] as! Int }
                    sent.append(ids)
                    if ids.contains(0) {
                        completion(.success(#"[{"id":0,"parts":[{"kind":"action","text":"Атакую d20+5."}]},{"id":1,"parts":[{"kind":"unclassified","text":"Да."}]}]"#))
                    } else { completion(.failure(URLError(.notConnectedToInternet))) }
                } else { summaryCalls += 1; completion(.success("### События\n\nГерой атаковал.")) }
            }
        }, completion: { continuation.resume(returning: $0) })
    }
    precondition(summaryCalls == 1 && first.classifications.count == 2 && progressWrites >= 2)
    precondition(sent == [[0, 1, 2], [2]])
    // Simulate exit before publication. A fresh reader must recover both the summary
    // and a valid unclassified turn, independent of the provider or batch cache.
    var resumed = try SessionAnalysis.Input(session: session, scope: scope, checkpointDirectory: checkpoints)
    precondition(resumed.status.summaryReady && resumed.status.completed == 2 && resumed.status.needsPublication)
    settings.markdownOptions.batchSize = 1
    settings.providers[0].model = "different-model"
    sent = []
    let completed = await withCheckedContinuation { continuation in
        MarkdownArchiveAnalysis.prepare(resumed.entry, settings: settings,
            initial: .init(options: settings.markdownOptions, summary: resumed.checkpoint.summary,
                           classifications: resumed.checkpoint.classifications),
            request: { _, prompt, text, completion in
                DispatchQueue.main.async {
                    precondition(prompt == MarkdownArchiveAnalysis.speechPrompt)
                    let turns = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [[String: Any]]
                    sent.append(turns.map { $0["id"] as! Int })
                    completion(.success(#"[{"id":2,"parts":[{"kind":"action","text":"1. Открываю [дверь]."}]}]"#))
                }
            }, completion: { continuation.resume(returning: $0) })
    }
    precondition(sent == [[2]] && completed.summary == first.summary && completed.classifications.count == 3)
    resumed.checkpoint.summary = completed.summary
    resumed.checkpoint.classifications = completed.classifications
    try resumed.publish(completed, scope: scope)
    resumed.checkpoint.needsPublication = false
    try resumed.persist(in: checkpoints)
    let afterRaw = try Data(contentsOf: base)
    precondition(afterRaw == raw)
    let loaded = try CampaignChronicle.load(scope)
    precondition(loaded.count == 1 && loaded[0].summary.contains("Герой атаковал."))
    let ready = try SessionAnalysis.Input(session: loaded[0], scope: scope, checkpointDirectory: checkpoints)
    precondition(!ready.status.needsWork(options))
    // Archive changes made during analysis must never be overwritten.
    var conflict = ready
    let edited = try String(contentsOf: ready.destination, encoding: .utf8) + "\n## Заметки ведущего\n\nРучная правка.\n"
    try edited.write(to: ready.destination, atomically: true, encoding: .utf8)
    do {
        try conflict.publish(completed, scope: scope)
        preconditionFailure("An edited note must survive analysis")
    } catch CampaignChronicle.Failure.replaced {}
    let kept = try String(contentsOf: ready.destination, encoding: .utf8)
    precondition(kept == edited)

    // When only summary is missing, never submit finished speech, including
    // unclassified turns. Also check that legacy formatted notes can seed progress.
    let summaryOnly = HistoryEntry(id: UUID(), date: Date(), text: entry.text, raw: nil, model: nil,
                                   speakerTurns: entry.speakerTurns, partyName: campaign.name, campaignID: campaign.id)
    let summaryBase = try MarkdownArchive.destination(for: summaryOnly, in: vault)
    let classifyOnly = MarkdownArchive.Options(classifySpeech: true, keepBeforeAI: true)
    let exported = MarkdownArchive.export([summaryOnly], to: vault, contents: [
        summaryOnly.id: .init(options: classifyOnly, classifications: completed.classifications)
    ])
    precondition(exported.saved == 2 && FileManager.default.fileExists(atPath: summaryBase.path))
    let summarySession = try CampaignChronicle.load(scope).first { $0.id == summaryOnly.id }!
    var prepared = try SessionAnalysis.Input(session: summarySession, scope: scope, checkpointDirectory: checkpoints)
    precondition(prepared.status.completed == 2 && !prepared.status.summaryReady)
    prepared.checkpoint.classifications = completed.classifications
    prepared.checkpoint.attempted = true
    try prepared.persist(in: checkpoints)
    let afterRestart = try SessionAnalysis.Input(session: summarySession, scope: scope, checkpointDirectory: checkpoints)
    precondition(afterRestart.status.action(options) == "Повторить создание саммари")
    var requestedSummary = 0
    let finalSummary = await withCheckedContinuation { continuation in
        MarkdownArchiveAnalysis.prepare(afterRestart.entry, settings: settings, initial: .init(options: options,
            classifications: afterRestart.checkpoint.classifications), request: { _, prompt, _, completion in
                DispatchQueue.main.async {
                    precondition(prompt != MarkdownArchiveAnalysis.speechPrompt)
                    requestedSummary += 1
                    completion(.success("Сессия завершена."))
                }
            }, completion: { continuation.resume(returning: $0) })
    }
    precondition(finalSummary.summary == "Сессия завершена." && requestedSummary == 1
                 && finalSummary.classifications == completed.classifications)
    print("OK: ручной анализ — сохранение этапов, повтор только пропущенной реплики, смена модели и защита Markdown")
}

private func testChronicleLimit(scope: CampaignChronicle.Scope, sessions: [CampaignChronicle.Session]) async throws {
    let scene = CampaignChronicle.Session(id: UUID(), number: 2, date: sessions[0].date,
        summary: "Ice mephits circled the boulders.\nThe mephits attacked with frost to defend the ritual. PRIVATE_NAVIGATION",
        file: sessions[0].file, fragments: [
            .init(speaker: "GM", text: "Five mephits are circling."),
            .init(speaker: "GM", text: "A frost spell."),
            .init(speaker: "GM", text: "The method shouts about the ritual and casts a ray of frost.")
        ])
    let navigation = try ChronicleSearch(question: "Что было с мифитами на прошлой сессии?",
                                         sessions: [scene], scope: scope, check: {})
    let hits = try await navigation.call("chronicle_search", arguments: ["terms": ["mephit"], "session": 2])
    let dialogue = try ChronicleSearch.object(hits)["sources"] as! [ChronicleSearch.Object]
    precondition(dialogue.compactMap { $0["id"] as? String } == ["s1", "s3"])
    precondition(!hits.contains("PRIVATE_NAVIGATION") && !hits.contains("boulders"))

    func makeSearch() throws -> ChronicleSearch {
        try ChronicleSearch(question: "Где Вельмар?", sessions: sessions, scope: scope, check: {})
    }
    let search = try makeSearch()
    for remaining in (0..<ChronicleSearch.maxCalls).reversed() {
        let page = try await search.call("chronicle_search", arguments: ["terms": ["вельмар"]])
        let data = try ChronicleSearch.object(page)
        precondition(data["remainingCalls"] as? Int == remaining)
        precondition(data["finalAnswerRequired"] as? Bool == (remaining == 0))
    }
    do {
        _ = try await search.call("chronicle_search", arguments: ["terms": ["новое"]])
        preconditionFailure("Extra tool call")
    } catch CampaignChronicle.Failure.limit {}
    let answer = try await search.finishAtLimit { system, payload in
        let data = try ChronicleSearch.object(payload)
        let rows = data["sources"] as! [ChronicleSearch.Object]
        precondition(rows.compactMap { $0["id"] as? String } == ["s1", "s2"])
        precondition(!payload.contains("мельницы") && !payload.contains("новое событие"))
        precondition(!system.contains("chronicle_search") && payload.contains("Где Вельмар?"))
        return #"{"status":"found","facts":[{"text":"У ворот.","sources":["s1"]},{"text":"Ошибка.","sources":["s3"]}]}"#
    }
    let metrics = await search.metrics
    precondition(metrics.calls == 10 && metrics.partial && answer.sources.map(\.id) == ["s1"])
    let kept = try await search.finishAtLimit { _, _ in preconditionFailure("Repeated synthesis") }
    precondition(kept == answer)
    let incomplete = try makeSearch()
    _ = try await incomplete.call("chronicle_search", arguments: ["terms": ["вельмар"]])
    guard case .done(let partial) = try await incomplete.review(#"{"status":"incomplete","facts":[{"text":"У ворот.","sources":["s1"]}]}"#)
        else { preconditionFailure("Dropped available evidence") }
    precondition(partial == answer)
    let unsupported = try makeSearch()
    _ = try await unsupported.call("chronicle_search", arguments: ["terms": ["вельмар"]])
    do {
        _ = try await unsupported.finishAtLimit { _, _ in #"{"status":"not_found","facts":[]}"# }
        preconditionFailure("Reported an incomplete search as absence")
    } catch CampaignChronicle.Failure.limit {}
    do {
        _ = try await unsupported.finishAtLimit { _, _ in preconditionFailure("Unbounded retry") }
        preconditionFailure("Unexpected second attempt")
    } catch CampaignChronicle.Failure.limit {}
    print("OK: ответ по найденным репликам после 10 вызовов, без повторного поиска и подмены ссылок")
}

private func testChronicleIndex(_ scope: CampaignChronicle.Scope, sessions: [CampaignChronicle.Session], root: URL) async throws {
    let dir = root.appendingPathComponent("fts")
    let index = ChronicleIndex(directory: dir)
    let file = dir.appendingPathComponent(scope.campaignID.uuidString + ".sqlite")
    try await index.createIfAbsent(scope.campaignID)
    let initialCount = try queryIndex(file.path, "SELECT count(*) FROM dialogue")
    precondition(initialCount == "0")
    let sample = sessions[0]
    func archive(_ fragments: [String], history: [HistoryEntry] = []) throws -> CodexArchive {
        let session = CampaignChronicle.Session(id: sample.id, number: sample.number, date: sample.date, summary: "OnlySummary",
                                               file: sample.file, fragments: fragments.map { .init(speaker: "GM", text: $0) })
        return try CodexArchive(sessions: [session], scope: scope, history: history)
    }
    func entry(_ words: String, _ offset: Double, name: String? = nil, campaign: UUID? = nil) -> HistoryEntry {
        HistoryEntry(id: UUID(), date: sample.date.addingTimeInterval(offset), text: words, raw: nil, model: nil,
                     speakerTurns: [.init(profileID: nil, text: words)], partyName: name ?? scope.name, campaignID: campaign)
    }
    let blocks = ["**Действие персонажа:** Rolls.\n\n**Речь персонажа:** Now!",
                  "**Внеигровое общение:** Hello.", "**Речь персонажа:** Mephit!\n\n**Оригинал**\n\n> mephit"]
    let history = [entry("mephit", 2), entry("hello", 1), entry("rolls now", 0)]
    let clean = try archive(blocks, history: history)
    precondition(clean.documents["s2"]?.lines.map(\.text) == ["rolls now", "hello", "mephit"])
    for mismatch in [entry("changed", 1), entry("hello", 1, name: "Other"), entry("hello", 1, campaign: UUID())] {
        let dropped = try archive(blocks, history: [history[0], mismatch, history[2]])
        precondition(dropped.documents["s2"]?.missing == 2 && dropped.documents["s2"]?.lines.first?.text == "mephit")
    }
    var stats = try await index.prepare(clean)
    precondition(stats.rows == 3 && stats.skipped == 0 && stats.changed == 1)
    let found = try queryIndex(file.path, "SELECT position FROM dialogue_fts WHERE dialogue_fts MATCH 'mephit* OR OnlySummary'")
    precondition(found == "3")
    let old = try Data(contentsOf: file)
    let reopened = ChronicleIndex(directory: dir)
    try await reopened.createIfAbsent(scope.campaignID)
    let restored = try Data(contentsOf: file)
    precondition(restored == old)
    stats = try await reopened.prepare(clean)
    let current = try Data(contentsOf: file)
    precondition(stats.changed == 0 && old == current)
    let copy = dir.appendingPathComponent("workspace")
    try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
    let complete = try CodexArchive(sessions: sessions, scope: scope)
    stats = try await index.prepare(complete, workspace: copy)
    precondition(stats.changed == 2)
    let stale = try queryIndex(file.path, "SELECT count(*) FROM dialogue_fts WHERE dialogue_fts MATCH 'mephit'")
    precondition(stale == "0")
    let reduced = try CodexArchive(sessions: [sample], scope: scope)
    stats = try await index.prepare(reduced)
    let deleted = try queryIndex(file.path, "SELECT count(*) FROM dialogue_fts WHERE dialogue_fts MATCH 'вельмар'")
    let snapshot = try queryIndex(copy.appendingPathComponent(ChronicleIndex.filename).path,
                                  "SELECT count(*) FROM dialogue_fts WHERE dialogue_fts MATCH 'вельмар'")
    precondition(stats.changed == 1 && deleted == "0" && snapshot == "2")
    try Data("invalid".utf8).write(to: file)
    stats = try await index.prepare(reduced)
    precondition(stats.changed == 1 && stats.rows == 1)
    stats = try await index.prepare(reduced, rebuild: true)
    precondition(stats.changed == 1 && stats.rows == 1)
    let empty = try CodexArchive(sessions: [], scope: scope)
    stats = try await index.prepare(empty)
    let remaining = try queryIndex(file.path, "SELECT count(*) FROM sessions")
    precondition(stats.rows == 0 && remaining == "0")
    print("OK: SQLite FTS5 — оригиналы, объединённые сессии, правки, удаление, изоляция снимка и восстановление")
}

private func queryIndex(_ path: String, _ sql: String) throws -> String {
    var db: OpaquePointer?, stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt); sqlite3_close(db) }
    guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
          sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw CampaignChronicle.Failure.invalidNote }
    var rows: [String] = []
    var code = sqlite3_step(stmt)
    while code == SQLITE_ROW {
        rows.append(String(cString: sqlite3_column_text(stmt, 0)))
        code = sqlite3_step(stmt)
    }
    guard code == SQLITE_DONE else { throw CampaignChronicle.Failure.invalidNote }
    return rows.joined(separator: "\n")
}

// Exercise the real stdio client without a network connection or an account.
func simulateChronicleCodex() throws {
    typealias Object = ChronicleSearch.Object
    func receive() throws -> Object {
        guard let line = readLine() else { throw CampaignChronicle.Failure.agent }
        return try ChronicleSearch.object(line)
    }
    func send(_ value: Object) throws {
        FileHandle.standardOutput.write(Data((try ChronicleSearch.json(value) + "\n").utf8))
    }
    func complete(_ text: String) throws {
        try send(["method": "item/completed", "params": ["item": ["type": "agentMessage", "text": text]]])
        try send(["method": "turn/completed", "params": ["turn": ["status": "completed"]]])
    }
    _ = try receive()
    try send(["id": 1, "result": [:]])
    _ = try receive()
    let thread = try receive()["params"] as! Object
    let mode = thread["model"] as! String
    let cwd = thread["cwd"] as! String
    precondition(thread["permissions"] as? String == "chronicle" && thread["approvalPolicy"] as? String == "never")
    precondition(thread["dynamicTools"] == nil && thread["isolatedDynamicTools"] == nil)
    precondition(thread["runtimeWorkspaceRoots"] as? [String] == [cwd])
    try send(["id": 2, "result": [
        "thread": ["ephemeral": true, "id": "test"] as Object,
        "cwd": cwd, "runtimeWorkspaceRoots": [cwd], "approvalPolicy": "never",
        "activePermissionProfile": ["id": mode == "unsafe" ? ":read-only" : "chronicle"],
        "sandbox": ["type": "readOnly", "networkAccess": false] as Object
    ] as Object])
    if mode == "unsafe" { return }
    let probe = try receive()
    precondition(probe["method"] as? String == "command/exec")
    precondition(!FileManager.default.fileExists(atPath: ChronicleIndex.filename))
    try send(["id": 5, "result": ["exitCode": mode == "unrestricted" ? 3 : 0, "stdout": "verified"] as Object])
    if mode == "unrestricted" { return }
    let turn = try receive()
    precondition(turn["method"] as? String == "turn/start")
    let path = ChronicleIndex.filename
    let contents = try queryIndex(path, "SELECT text FROM dialogue_fts WHERE dialogue_fts MATCH 'вельмар' ORDER BY position")
    precondition(contents.contains("Вельмар у северных ворот.") && !contents.contains("мельницы"))
    let summary = try queryIndex(path, "SELECT summary FROM sessions WHERE id='s1'")
    precondition(summary.contains("мельницы"))
    let entries = try FileManager.default.contentsOfDirectory(atPath: ".")
    precondition(entries == [path])
    if mode == "conversation" {
        var request = turn
        for step in 0...1 {
            let params = request["params"] as! Object
            precondition(params["threadId"] as? String == "test")
            precondition(params["effort"] as? String == (step == 0 ? "low" : "high"))
            let payload = try ChronicleSearch.object((params["input"] as! [Object])[0]["text"] as! String)
            precondition(payload["question"] as? String == (step == 0 ? "Где Вельмар?" : "А что он передал?"))
            precondition(payload["history"] == nil)
            try send(["method": "item/completed", "params": ["threadId": "test", "item": [
                "type": "commandExecution", "status": "completed", "exitCode": 0, "aggregatedOutput": contents
            ] as Object] as Object])
            try send(["method": "thread/tokenUsage/updated", "params": ["tokenUsage": ["total": ["totalTokens": 200000 + 90000 * step]]]])
            try complete(#"{"status":"found","facts":[{"text":"У ворот.","sources":[{"session":"s1","startLine":1,"endLine":1,"quote":"северных ворот"}]}]}"#)
            guard step == 0, let line = readLine() else { return }
            request = try ChronicleSearch.object(line)
            precondition(request["method"] as? String == "turn/start")
        }
        return
    }
    if mode == "provider" {
        try send(["method": "error", "params": ["willRetry": false]])
        return
    }
    for i in 1...14 {
        try send(["method": "item/completed", "params": ["threadId": "test", "item": [
            "type": "commandExecution", "status": "completed", "exitCode": 0, "aggregatedOutput": contents
        ] as Object] as Object])
        try send(["method": "thread/tokenUsage/updated", "params": ["tokenUsage": ["total": ["totalTokens": i * 100]]]])
    }
    try complete(#"{"status":"found","facts":[{"text":"У ворот.","sources":[{"session":"s1","startLine":1,"endLine":1,"quote":"северных ворот"}]},{"text":"Передал письмо.","sources":[{"session":"session-1/summary.md","startLine":1,"endLine":1,"quote":"мельницы"}]}]}"#)
    let retry = try receive()
    let params = retry["params"] as! Object
    let input = params["input"] as! [Object]
    let text = input[0]["text"] as! String
    precondition(retry["method"] as? String == "turn/start" && params["threadId"] as? String == "test")
    precondition(text.contains("session_id") && text.contains("[2]"))
    if mode == "repair" {
        try complete(#"{"status":"found","facts":[{"text":"Передал письмо.","sources":[{"session":"s1","startLine":2,"endLine":2,"quote":"передал письмо"}]}]}"#)
    } else {
        try complete(#"{"status":"found","facts":[{"text":"Ошибка.","sources":[{"session":"s1","startLine":2,"endLine":2,"quote":"не было письма"}]}]}"#)
    }
}

private func testChronicleRepair(scope: CampaignChronicle.Scope, sessions: [CampaignChronicle.Session]) async throws {
    let archive = try CodexArchive(sessions: sessions, scope: scope)
    let ref: ChronicleSearch.Object = ["session": "s1", "startLine": 1, "endLine": 2, "quote": "передал письмо"]
    let sources = archive.evidence([ref, ref])
    precondition(sources?.count == 1 && sources?.first?.campaignID == scope.campaignID)
    precondition(sources?.first?.text == "Гейммастер · Вельмар у северных ворот.\nИгрок · Вельмар передал письмо.")
    let invalid: [ChronicleSearch.Object] = [
        ["session": "../s1"], ["session": "/s1"], ["session": "session-1/summary.md"],
        ["session": "s2", "endLine": 1], ["startLine": 0], ["endLine": 3], ["startLine": 2, "endLine": 1],
        ["startLine": true], ["endLine": 1], ["quote": " "], ["quote": "у мельницы"]
    ]
    for fields in invalid {
        precondition(archive.evidence([ref, ref.merging(fields) { _, new in new }]) == nil)
    }
    let options = CodexChronicle.Reasoning(model: "model", result: ["data": [[
        "model": "model", "defaultReasoningEffort": "high",
        "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "high"]]
    ] as ChronicleSearch.Object]])
    precondition(options?.selection("unknown") == "high" && options?.selection("low") == "low")
    let chat = CodexChronicle.Dialogue()
    let snapshot = try await ChronicleIndex.shared.snapshot(archive)
    for step in [0, 1, 0] {
        let q = step == 0 ? "Где Вельмар?" : "А что он передал?"
        let request = try ChronicleSearch(question: q, sessions: sessions, scope: scope,
                                          nativeFiles: true, prepared: snapshot.archive, check: {})
        _ = try await chat.ask(url: URL(fileURLWithPath: CommandLine.arguments[0]), model: "conversation", token: "dummy",
                               search: request, snapshot: snapshot, effort: step == 0 ? "low" : "high")
        let tokens = await request.metrics.tokens
        precondition(tokens == (step == 0 ? 200000 : 90000))
        if step == 1 { await chat.reset() }
    }
    await chat.reset()
    print("OK: один поток Codex, два уровня рассуждений, токены за вопрос и ручной сброс")
    let limited = try ChronicleSearch(question: "Где Вельмар?", sessions: sessions, scope: scope, nativeFiles: true, check: {})
    try await limited.recordUsage(CodexChronicle.maxTokens)
    do {
        try await limited.recordUsage(CodexChronicle.maxTokens + 1)
        preconditionFailure("Unbounded token usage")
    } catch CampaignChronicle.Failure.limit {}

    func makeSearch() throws -> ChronicleSearch {
        try ChronicleSearch(question: "Где Вельмар?", sessions: sessions, scope: scope, check: {})
    }
    for mode in ["repair", "partial", "provider", "unsafe", "unrestricted"] {
        let search = try ChronicleSearch(question: "Где Вельмар?", sessions: sessions, scope: scope,
                                         nativeFiles: true, check: {})
        do {
            let answer = try await CodexChronicle.execute(url: URL(fileURLWithPath: CommandLine.arguments[0]),
                                                          model: mode, token: "dummy", search: search)
            let metrics = await search.metrics
            precondition(metrics.calls == 14 && metrics.tokens == 1400 && metrics.correction == .invalidSource)
            precondition(metrics.partial == (mode == "partial"))
            precondition(answer.sources.map(\.text) == (mode == "repair"
                ? ["Вельмар у северных ворот.", "Вельмар передал письмо."] : ["Вельмар у северных ворот."]))
            precondition(answer.facts.map(\.text) == (mode == "repair" ? ["У ворот.", "Передал письмо."] : ["У ворот."]))
        } catch CampaignChronicle.Failure.agent {
            precondition(mode == "unsafe" || mode == "unrestricted")
        } catch CampaignChronicle.Failure.provider {
            precondition(mode == "provider")
        }
    }

    let mixed = #"{"status":"found","facts":[{"text":"У ворот.","sources":["s1"]},null,{"text":"Сомнительно.","sources":["s1","s3"]}]}"#
    let search = try makeSearch()
    var steps = 0
    let answer = try await ChronicleAgent.runSteps(search: search) { _, payload in
        steps += 1
        switch steps {
        case 1: return #"{"tool":"chronicle_search","arguments":{"terms":["вельмар"]}}"#
        case 2: return mixed
        case 3:
            let request = try ChronicleSearch.object(payload)
            precondition(request["remaining"] as? Int == 0 && payload.contains("previousAnswer"))
            return "invalid"
        default: preconditionFailure("Repeated repair")
        }
    }
    precondition(steps == 3 && answer.facts.map(\.text) == ["У ворот."])
    let frozen = try makeSearch()
    _ = try await frozen.call("chronicle_search", arguments: ["terms": ["вельмар"]])
    guard case .correct = try await frozen.review(mixed) else { preconditionFailure("Missing repair") }
    do {
        _ = try await frozen.call("chronicle_read", arguments: ["ids": ["s1"]])
        preconditionFailure("Repeated search")
    } catch CampaignChronicle.Failure.invalidTool {}
    let kept = try await frozen.recover(CampaignChronicle.Failure.timeout)
    precondition(kept == answer)
    do {
        _ = try await frozen.recover(CancellationError())
        preconditionFailure("Ignored cancellation")
    } catch is CancellationError {}
    let order = try makeSearch()
    _ = try await order.call("chronicle_search", arguments: ["terms": ["вельмар"]])
    _ = try await order.review(#"{"status":"found","facts":[{"text":"У ворот.","sources":["s5"]},{"text":"Передал письмо.","sources":["s2"]}]}"#)
    guard case .done(let ordered) = try await order.review(#"{"status":"found","facts":[{"text":"У ворот.","sources":["s1"]}]}"#)
        else { preconditionFailure("Extra correction") }
    precondition(ordered.sources.map(\.id) == ["s1", "s2"])
    let tool = try makeSearch()
    var attempts = 0
    do {
        _ = try await ChronicleAgent.runSteps(search: tool) { _, _ in
            attempts += 1
            return #"{"tool":"chronicle_read","arguments":{"ids":["s999"]}}"#
        }
        preconditionFailure("Unbounded tool recovery")
    } catch CampaignChronicle.Failure.invalidTool { precondition(attempts == 2) }
    let bad = try makeSearch()
    _ = try await bad.call("chronicle_search", arguments: ["terms": ["вельмар"]])
    let invented = #"{"status":"found","facts":[{"text":"Сомнительно.","sources":["s999"]}]}"#
    _ = try await bad.review(invented)
    do {
        _ = try await bad.review(invented)
        preconditionFailure("Accepted invented evidence")
    } catch CampaignChronicle.Failure.invalidSource {}
    print("OK: подсказки саммари, исправление ссылок в одном диалоге Codex, частичный ответ и отмена")
}
