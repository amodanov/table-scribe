import Foundation

func testChronicle(in root: URL) async throws {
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
    let result = try await CampaignChronicle.answer(question: "Где Вельмар?", scope: scope, sessions: sessions) { payload in
        precondition(payload.contains(current.id.uuidString) && payload.contains("Где Вельмар?"))
        precondition(!payload.contains("SECRET_") && !payload.contains(neighbor.id.uuidString) && !payload.contains(vault.path))
        return "У северных ворот. [s1]\nЖдёт у мельницы. [s2]"
    }
    precondition(result.facts.count == 2 && result.sources.count == 2)
    for invalid in ["Неподтверждённый факт.", "Факт [s999]", "Факт [s1] [s999]", "Факт [s1] без ссылки в конце"] {
        do { _ = try CampaignChronicle.validated(invalid, sources: sourceList); preconditionFailure("Accepted invalid answer") }
        catch CampaignChronicle.Failure.invalidAnswer {}
    }
    let missing = try CampaignChronicle.validated(CampaignChronicle.missingAnswer, sources: sourceList)
    precondition(missing.isEmpty)
    var calls = 0
    let split = try await CampaignChronicle.answer(question: "Вельмар", scope: scope, sessions: sessions) { payload in
        calls += 1
        let json = try JSONSerialization.jsonObject(with: Data(payload.utf8)) as! [String: Any]
        let sources = json["sources"] as! [[String: Any]]
        if sources.count > 1 { throw AIClient.AIError.contextLimit }
        return "Факт [\(sources[0]["id"]!)]"
    }
    precondition(calls == 5 && split.facts.count == 1 && split.sources.count == 3)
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
    print("OK: хроника, изоляция кампаний, источники и разбиение контекста")
}
