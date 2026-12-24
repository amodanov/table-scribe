import Foundation

/// One question, one validated Markdown snapshot. The agent cannot name paths or campaigns.
actor ChronicleSearch {
    typealias Failure = CampaignChronicle.Failure
    typealias Answer = CampaignChronicle.Answer
    typealias Object = [String: Any]
    static let maxCalls = 10
    static let maxBytes = 48_000
    static let tools: [Object] = [
        ["name": "chronicle_search", "description": "Find 1–12 literal substrings in dialogue and speaker names, plus related dialogue from the same scene. Omit session for all sessions. Continue via nextOffset.",
         "inputSchema": ["type": "object", "additionalProperties": false, "required": ["terms"], "properties": [
            "terms": ["type": "array", "items": ["type": "string"], "maxItems": 12, "minItems": 1] as Object,
            "session": ["type": "integer"], "offset": ["type": "integer"]
         ] as Object] as Object],
        ["name": "chronicle_read", "description": "Read the surrounding dialogue within the same session for up to three returned source IDs.",
         "inputSchema": ["type": "object", "additionalProperties": false, "required": ["ids"], "properties": [
            "ids": ["type": "array", "items": ["type": "string"], "maxItems": 3, "minItems": 1] as Object
         ]] as Object]
    ]

    struct Metrics {
        var calls = 0, bytes = 0, fragments = 0
        var correction: Failure?
        var partial = false
        var tokens: Int?
        var index: ChronicleIndex.Stats?
    }
    private(set) var metrics = Metrics()
    private let sources: [CampaignChronicle.Source]
    private let normalized: [String]
    private let summaries: [(number: Int, text: String)]
    private var savedFacts: [CampaignChronicle.Fact] = []
    private var requestedSynthesis = false
    private var rejectedPositions: [Int] = []
    private(set) var requiresFinalAnswer = false
    private var seen = [String: Int]()
    private var searched = false
    private var pendingPages = Set<String>()
    nonisolated let input: String
    nonisolated let archive: CodexArchive?
    private let progress: @MainActor (Metrics) -> Void
    private let check: @MainActor () throws -> Void

    init(question: String, sessions: [CampaignChronicle.Session], scope: CampaignChronicle.Scope,
         nativeFiles: Bool = false, prepared: CodexArchive? = nil,
         progress: @escaping @MainActor (Metrics) -> Void = { _ in },
         check: @escaping @MainActor () throws -> Void) throws {
        self.progress = progress
        self.check = check
        guard let latest = sessions.first else { throw Failure.invalidNote }
        let request: Object = ["question": question, "latestSession": latest.number, "sessions": sessions.count]
        if nativeFiles {
            let data = try prepared ?? CodexArchive(sessions: sessions, scope: scope)
            guard data.campaignID == scope.campaignID else { throw Failure.ambiguous }
            guard let latestID = data.latestID else { throw Failure.invalidNote }
            archive = data
            input = try Self.json(request.merging(["latestID": latestID]) { _, new in new })
            sources = []
            normalized = []
            summaries = []
            return
        }
        archive = nil
        input = try Self.json(request)
        let items = CampaignChronicle.sources(for: sessions, campaignID: scope.campaignID)
        guard !items.isEmpty else { throw Failure.invalidNote }
        sources = items
        summaries = try sessions.compactMap { session in
            try Task.checkCancellation()
            guard !session.fragments.isEmpty, !session.summary.isEmpty else { return nil }
            return (session.number, Self.fold(session.summary))
        }
        normalized = try items.map {
            try Task.checkCancellation()
            return Self.fold(($0.speaker ?? "") + " " + $0.text)
        }
    }

    private static func fold(_ value: String) -> String {
        value.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    static func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }

    static func object(_ text: String) throws -> Object {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("```"), body.hasSuffix("```"), let line = body.firstIndex(of: "\n") {
            body = String(body[line...].dropLast(3))
        }
        guard body.utf8.count <= 64_000,
              let value = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? Object else { throw Failure.invalidAnswer }
        return value
    }

    func verify() async throws {
        try Task.checkCancellation()
        try await check()
    }

    // Rank uncommon scene words above recurring speaker names. Keep the latest
    // occurrence first for ties, even when the answer is in an early session.
    private func matches(terms: [String], session: Int?) throws -> [Int] {
        var frequency = [Int](repeating: 0, count: terms.count)
        var buckets: [Int: [Int]] = [:]
        for i in sources.indices.reversed() {
            if i % 128 == 0 { try Task.checkCancellation() }
            guard session == nil || sources[i].session == session else { continue }
            var mask = 0
            for j in terms.indices where normalized[i].contains(terms[j]) {
                frequency[j] += 1
                mask |= 1 << j
            }
            if mask != 0 { buckets[mask, default: []].append(i) }
        }
        let weights = frequency.map { log(1 + Double(sources.count) / Double(max(1, $0))) }
        let scores = buckets.keys.map { mask in
            (mask, terms.indices.reduce(0.0) { $0 + (mask & (1 << $1) != 0 ? weights[$1] : 0) })
        }
        let direct = scores.sorted { a, b in
            a.1 == b.1 ? a.0 < b.0 : a.1 > b.1
        }.flatMap { buckets[$0.0] ?? [] }
        guard let first = direct.first else { return [] }
        let related = try sceneMatches(terms: terms, session: sources[first].session)
        guard !related.isEmpty else { return direct }
        var included = Set<Int>()
        return (Array(direct.prefix(3)) + related + direct).filter { included.insert($0).inserted }
    }

    // Transcription can lose a name halfway through a scene. Use distinctive
    // words occurring together in a matched summary line to locate actual dialogue.
    // Only the dialogue can leave the search or receive a citation.
    private func sceneMatches(terms: [String], session: Int) throws -> [Int] {
        guard let summary = summaries.first(where: { $0.number == session }) else { return [] }
        let keywords = terms.filter { $0.count >= 4 }
        guard !keywords.isEmpty else { return [] }
        func words(_ text: Substring) -> Set<String> {
            Set(text.split { !$0.isLetter }.filter { $0.count >= 5 }.map(String.init))
        }
        let lines = summary.text.split(whereSeparator: \.isNewline).lazy
            .filter { line in keywords.contains { line.contains($0) } }
            .prefix(12).map { words($0.prefix(800)) }
        let anchors = Array(lines)
        guard !anchors.isEmpty else { return [] }
        let vocabulary = Set(anchors.joined())
        var frequency: [String: Int] = [:]
        var candidates: [(index: Int, words: Set<String>)] = []
        var count = 0
        for i in sources.indices where sources[i].session == session {
            try Task.checkCancellation()
            count += 1
            let overlap = words(Self.fold(sources[i].text)[...]).intersection(vocabulary)
            for word in overlap { frequency[word, default: 0] += 1 }
            if overlap.count >= 2 { candidates.append((i, overlap)) }
        }
        var scores: [Int: Double] = [:]
        for anchor in anchors {
            let rare = anchor.filter { frequency[$0, default: 0] <= max(2, count / 40) }
            for candidate in candidates {
                let hits = candidate.words.intersection(rare)
                guard hits.count >= 2 else { continue }
                let score = hits.sorted().reduce(0.0) { $0 + log(1 + Double(count) / Double(frequency[$1, default: 1])) }
                scores[candidate.index] = max(scores[candidate.index, default: 0], score)
            }
        }
        return scores.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(4).map(\.key)
    }

    // Keep summary text local. A hint can narrow a follow-up search but never
    // enters the dialogue index, the citation allowlist or the page count.
    private func suggestions(terms: Set<String>, session: Int?) throws -> [Int] {
        var scores: [Int: Int] = [:]
        for summary in summaries where session == nil || session == summary.number {
            try Task.checkCancellation()
            let hits = terms.filter { summary.text.contains($0) }.count
            if hits > 0 { scores[summary.number] = max(scores[summary.number] ?? 0, hits) }
        }
        return scores.sorted { ($0.value, $0.key) > ($1.value, $1.key) }.prefix(5).map(\.key)
    }

    func recordIndex(_ stats: ChronicleIndex.Stats) async {
        metrics.index = stats
        await progress(metrics)
    }

    func recordCommand(outputBytes: Int, succeeded: Bool) async throws {
        try await verify()
        metrics.calls += 1
        metrics.bytes += outputBytes
        if succeeded { searched = true }
        await progress(metrics)
    }

    func recordUsage(_ tokens: Int) async throws {
        metrics.tokens = tokens
        await progress(metrics)
        guard tokens <= CodexChronicle.maxTokens else { throw Failure.limit }
    }

    func call(_ name: String, arguments: Object, remainingSteps: Int = maxCalls) async throws -> String {
        try await verify()
        guard archive == nil, !requiresFinalAnswer else { throw Failure.invalidTool }
        guard metrics.calls < Self.maxCalls else { throw Failure.limit }
        metrics.calls += 1
        await progress(metrics)
        var indices: [Int] = []
        var offset = 0
        var pageKey: String?
        var hints: [Int] = []
        switch name {
        case "chronicle_search":
            guard let raw = arguments["terms"] as? [String], (1...12).contains(raw.count),
                  Set(arguments.keys).isSubset(of: ["terms", "session", "offset"]) else { throw Failure.invalidTool }
            let terms = Set(raw.map { Self.fold($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
            guard terms.allSatisfy({ (1...100).contains($0.count) }) else { throw Failure.invalidTool }
            let session = arguments["session"] as? Int
            guard arguments["session"] == nil || session != nil else { throw Failure.invalidTool }
            guard let start = (arguments["offset"] ?? 0) as? Int else { throw Failure.invalidTool }
            offset = start
            guard (0...sources.count).contains(offset) else { throw Failure.invalidTool }
            indices = try matches(terms: terms.sorted(), session: session)
            pageKey = try Self.json([session ?? -1, terms.sorted()] as [Any])
            if offset == 0 { hints = try suggestions(terms: terms, session: session) }
        case "chronicle_read":
            guard let ids = arguments["ids"] as? [String], (1...3).contains(ids.count), arguments.count == 1 else {
                throw Failure.invalidTool
            }
            var window = Set<Int>()
            for id in ids {
                guard let center = seen[id] else { throw Failure.invalidTool }
                for i in max(0, center - 3)...min(sources.count - 1, center + 3)
                where sources[i].session == sources[center].session && sources[i].date == sources[center].date {
                    window.insert(i)
                }
            }
            indices = window.sorted()
        default: throw Failure.invalidTool
        }
        var items: [Object] = []
        var used = 0
        let capacity = min(14_000, Self.maxBytes - metrics.bytes) - 256
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        for i in indices.dropFirst(offset).prefix(name == "chronicle_search" ? 10 : 21) {
            let item = try encoder.encode(sources[i])
            guard used + item.count + 1 <= capacity else { break }
            used += item.count + 1
            if let row = try JSONSerialization.jsonObject(with: item) as? Object {
                items.append(row)
            }
        }
        let more = offset + items.count < indices.count
        if more && items.isEmpty { throw Failure.limit }
        let remaining = min(remainingSteps, Self.maxCalls - metrics.calls)
        let finish = remaining == 0 || Self.maxBytes - metrics.bytes - used < 2_000
        var result: Object = ["sources": items, "total": indices.count,
                              "remainingCalls": remaining, "finalAnswerRequired": finish]
        if !hints.isEmpty { result["suggestedSessions"] = hints }
        if more && !finish {
            if pageKey != nil { result["nextOffset"] = offset + items.count }
            else { result["truncated"] = true }
        }
        let text = try Self.json(result)
        guard metrics.bytes + text.utf8.count <= Self.maxBytes else { throw Failure.limit }
        // Only a delivered page may authorize citations or enter the final answer.
        for i in indices.dropFirst(offset).prefix(items.count) { seen[sources[i].id] = i }
        if let pageKey {
            if offset == 0 { searched = true }
            pendingPages.remove(pageKey + ":\(offset)")
            if more {
                pendingPages.insert(pageKey + ":\(offset + items.count)")
            }
        }
        metrics.bytes += text.utf8.count
        metrics.fragments = seen.count
        await progress(metrics)
        try await verify()
        return text
    }

    // Validate each fact atomically. A valid ID cannot vouch for a second,
    // fabricated ID in the same fact.
    struct Validation {
        let answer: Answer
        var issue: Failure?
        var rejected: [Int] = []
    }

    func validate(_ text: String) throws -> Validation {
        let response = try Self.object(text)
        guard searched, let status = response["status"] as? String,
              let rows = response["facts"] as? [Any] else { throw Failure.invalidAnswer }
        if status == "incomplete", rows.isEmpty { throw Failure.limit }
        if status == "not_found", rows.isEmpty {
            guard pendingPages.isEmpty else { throw Failure.limit }
            return Validation(answer: Answer(facts: []))
        }
        guard status == "found" || status == "incomplete", !rows.isEmpty else { throw Failure.invalidAnswer }
        var facts: [CampaignChronicle.Fact] = []
        var issue: Failure?
        var rejected: [Int] = []
        for (index, value) in rows.enumerated() {
            guard let row = value as? Object,
                  let fact = (row["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !fact.isEmpty, fact.range(of: #"(?i)https?://|\[s\d+\]"#, options: .regularExpression) == nil else {
                rejected.append(index + 1)
                if issue == nil { issue = .invalidAnswer }
                continue
            }
            let evidence: [CampaignChronicle.Source]
            if let archive {
                guard let resolved = archive.evidence(row["sources"]) else {
                    rejected.append(index + 1)
                    issue = .invalidSource
                    continue
                }
                evidence = resolved
            } else {
                guard let ids = row["sources"] as? [String], !ids.isEmpty,
                      ids.allSatisfy({ seen[$0] != nil }) else {
                    rejected.append(index + 1)
                    issue = .invalidSource
                    continue
                }
                var unique = Set<String>()
                evidence = ids.filter { unique.insert($0).inserted }.compactMap { seen[$0].map { sources[$0] } }
            }
            facts.append(.init(text: fact, sources: evidence))
        }
        if facts.isEmpty { throw issue ?? Failure.invalidAnswer }
        return Validation(answer: merged(facts), issue: status == "incomplete" ? .limit : issue, rejected: rejected)
    }

    private func merged(_ rows: [CampaignChronicle.Fact]) -> Answer {
        var facts: [CampaignChronicle.Fact] = []
        for row in rows {
            if let i = facts.firstIndex(where: { $0.text.caseInsensitiveCompare(row.text) == .orderedSame }) {
                for source in row.sources where !facts[i].sources.contains(source) { facts[i].sources.append(source) }
            } else { facts.append(row) }
        }
        return Answer(facts: facts)
    }

    enum Decision {
        case done(Answer)
        case correct(String)
    }

    // Both transports get one correction. Codex may reread its immutable
    // archive, while the other providers keep their existing source IDs.
    func review(_ text: String) async throws -> Decision {
        try await verify()
        let issue: Failure
        do {
            let result = try validate(text)
            let incoming = result.answer.facts
            if savedFacts.isEmpty {
                savedFacts = incoming
            } else {
                // Put repaired facts back in event order when all gaps were filled.
                if incoming.count == rejectedPositions.count {
                    for (position, fact) in zip(rejectedPositions, incoming) {
                        savedFacts.insert(fact, at: min(position - 1, savedFacts.count))
                    }
                } else {
                    savedFacts.append(contentsOf: incoming)
                }
                savedFacts = merged(savedFacts).facts
                if incoming.count < rejectedPositions.count { return .done(try await partial()) }
            }
            guard let failure = result.issue else {
                return .done(Answer(facts: savedFacts))
            }
            if failure == .limit { return .done(try await partial()) }
            rejectedPositions = result.rejected
            issue = failure
        } catch let error as Failure where error == .invalidSource || error == .invalidAnswer {
            issue = error
        }
        if metrics.correction != nil {
            guard !savedFacts.isEmpty else { throw issue }
            return .done(try await partial())
        }
        metrics.correction = issue
        requiresFinalAnswer = searched
        await progress(metrics)
        let scope = rejectedPositions.isEmpty ? "Сформируй ответ заново." :
            "Верни только исправления для фактов с номерами \(rejectedPositions) по порядку в предыдущем ответе, начиная с 1."
        if archive != nil {
            return .correct("""
            Перепроверь через sqlite3 строки dialogue. Проверь session_id и диапазон position от 1.
            quote должен дословно совпадать с частью одной реплики, без перевода и префикса. \(scope)
            """)
        }
        if !searched {
            return .correct("Сначала выполни chronicle_search, затем верни ответ в заданном JSON.")
        }
        let ids = seen.keys.sorted().joined(separator: ", ")
        return .correct("""
        Исправь ответ один раз, не вызывая инструменты. Используй только ранее полученные реплики.
        Допустимые id источников: \(ids). Верни JSON по исходной схеме. Не придумывай ссылки.
        \(scope) Если подтвердить их нельзя, верни not_found.
        """)
    }

    func correctTool() async throws -> String {
        try await verify()
        guard metrics.correction == nil else { throw Failure.invalidTool }
        metrics.correction = .invalidTool
        await progress(metrics)
        return "Проверь параметры инструмента. Для chronicle_read передай от одного до трёх уже полученных id. Не повторяй выполненный поиск."
    }

    // A model that requested another page at the limit has not necessarily
    // written any facts. Reserve one tool-free answer from the same provider.
    func finishAtLimit(generate: (String, String) async throws -> String) async throws -> Answer {
        try await verify()
        if !savedFacts.isEmpty { return try await partial() }
        guard searched, !seen.isEmpty, !requestedSynthesis else { throw Failure.limit }
        requestedSynthesis = true
        requiresFinalAnswer = true
        let rows: [Object] = seen.values.sorted().map { index in
            let source = sources[index]
            var row: Object = ["id": source.id, "session": source.session, "text": source.text,
                               "date": source.date.ISO8601Format()]
            if let speaker = source.speaker { row["speaker"] = speaker }
            return row
        }
        var payload = try Self.object(input)
        payload["sources"] = rows
        let system = CampaignChronicle.answerRules + """

        Поиск завершён. Ты получил все отобранные реплики по порядку. Инструментов нет.
        Ответь по ним сейчас, даже если можно подтвердить только часть событий. Укажи только факты с точными id.
        """
        let text = try await generate(system, Self.json(payload))
        try await verify()
        let result = try validate(text)
        // An interrupted search cannot establish absence from the campaign.
        guard !result.answer.isEmpty else { throw Failure.limit }
        savedFacts = result.answer.facts
        if result.issue != nil { return try await partial() }
        return result.answer
    }

    private func partial() async throws -> Answer {
        try await verify()
        metrics.partial = true
        await progress(metrics)
        return Answer(facts: savedFacts)
    }

    func recover(_ error: Error) async throws -> Answer {
        guard !(error is CancellationError), !savedFacts.isEmpty else { throw error }
        return try await partial()
    }
}
