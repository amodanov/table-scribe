import Foundation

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
                                                    summary: nil, text: "Вельмар у северных ворот."))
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
    precondition(sourceList.count == 3 && sourceList.allSatisfy { $0.campaignID == current.id })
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
        precondition(payload.contains("мельницы") && !payload.contains("новое событие"))
        if calls == 2 { return #"{"status":"found","facts":[{"text":"Ошибка","sources":["s3"]}]}"# }
        return #"{"status":"found","facts":[{"text":"У ворот.","sources":["s1","s1"]},{"text":"Ждёт у мельницы.","sources":["s2"]}]}"#
    }
    precondition(calls == 3 && result.facts.count == 2 && result.sources.count == 2)
    for invalid in ["Неподтверждённый факт.", #"{"status":"found","facts":[]}"#,
                    #"{"status":"found","facts":[{"text":"Факт","sources":["s3"]}]}"#,
                    #"{"status":"found","facts":[{"text":"Факт","sources":["s1","s999"]}]}"#,
                    #"{"status":"found","facts":[{"text":"Факт","sources":[]}]}"#] {
        do { _ = try await search.finish(invalid); preconditionFailure("Accepted invalid answer") }
        catch CampaignChronicle.Failure.invalidAnswer {}
    }
    let missing = try await search.finish(#"{"status":"not_found","facts":[]}"#)
    precondition(missing.isEmpty)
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
    do { _ = try await archive.finish(#"{"status":"not_found","facts":[]}"#); preconditionFailure("No search") }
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
        catch CampaignChronicle.Failure.invalidAnswer {}
    }
    let broad = try await archive.call("chronicle_search", arguments: ["terms": ["Filler"]])
    precondition(broad.contains("nextOffset"))
    do { _ = try await archive.finish(#"{"status":"not_found","facts":[]}"#); preconditionFailure("Incomplete search") }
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
    conversation.finish(retry.id, result: .success(missing))
    precondition(conversation.active?.id == next.id)
    conversation.finish(next.id, result: .success(result))
    precondition(conversation.messages.map(\.id) == [first.exchange.id, second.exchange.id])
    precondition(conversation.messages[0].answer == result && !conversation.scrollOnCompletion)

    if ProcessInfo.processInfo.environment["TABLESCRIBE_CODEX_MOCK"] == "1" {
        try await CodexChronicle.probe(model: "gpt-5.4")
        let local = try ChronicleSearch(question: "Меч?", sessions: many, scope: scope, check: {})
        let answer = try await CodexChronicle.execute(url: CodexChronicle.executable(), model: "gpt-5.4", token: "dummy",
                                                       search: local, endpoint: "http://127.0.0.1:60177/v1")
        precondition(answer.sources.first?.id == "s2")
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
    })
    let task = session.check(chat)
    search.configure(chat)
    await task?.value
    for _ in 0..<100 where search.status == .checking { await Task.yield() }
    precondition(session.status == .available && search.status.failed && checks == 1 && separate == 0)
    search.retry()
    for _ in 0..<100 where search.status == .checking { await Task.yield() }
    precondition(search.status == .available && checks == 2 && probes == 2)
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
