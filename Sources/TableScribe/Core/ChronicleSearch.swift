import Foundation

/// One question, one validated Markdown snapshot. The agent cannot name paths or campaigns.
actor ChronicleSearch {
    typealias Failure = CampaignChronicle.Failure
    typealias Object = [String: Any]
    static let maxCalls = 10
    static let maxBytes = 48_000
    static let tools: [Object] = [
        ["name": "chronicle_search", "description": "Find any of 1–12 literal substrings in dialogue, speakers and summaries, best matches first. Omit session for all sessions. Continue via nextOffset.",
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
    }
    private(set) var metrics = Metrics()
    private let sources: [CampaignChronicle.Source]
    private let normalized: [String]
    private var seen = [String: Int]()
    private var searched = false
    private var pendingPages = Set<String>()
    nonisolated let input: String
    private let progress: @MainActor (Metrics) -> Void
    private let check: @MainActor () throws -> Void

    init(question: String, sessions: [CampaignChronicle.Session], scope: CampaignChronicle.Scope,
         progress: @escaping @MainActor (Metrics) -> Void = { _ in },
         check: @escaping @MainActor () throws -> Void) throws {
        self.progress = progress
        self.check = check
        guard let latest = sessions.first else { throw Failure.invalidNote }
        let items = CampaignChronicle.sources(for: sessions, campaignID: scope.campaignID)
        guard !items.isEmpty else { throw Failure.invalidNote }
        sources = items
        normalized = try items.map {
            try Task.checkCancellation()
            return Self.fold(($0.speaker ?? "") + " " + $0.text)
        }
        input = try Self.json(["question": question, "latestSession": latest.number, "sessions": sessions.count])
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
        return scores.sorted { a, b in
            a.1 == b.1 ? a.0 < b.0 : a.1 > b.1
        }.flatMap { buckets[$0.0] ?? [] }
    }

    func call(_ name: String, arguments: Object) async throws -> String {
        try await verify()
        guard metrics.calls < Self.maxCalls else { throw Failure.limit }
        metrics.calls += 1
        await progress(metrics)
        var indices: [Int] = []
        var offset = 0
        var pageKey: String?
        switch name {
        case "chronicle_search":
            guard let raw = arguments["terms"] as? [String], (1...12).contains(raw.count),
                  Set(arguments.keys).isSubset(of: ["terms", "session", "offset"]) else { throw Failure.invalidAnswer }
            let terms = Set(raw.map { Self.fold($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
            guard terms.allSatisfy({ (1...100).contains($0.count) }) else { throw Failure.invalidAnswer }
            let session = arguments["session"] as? Int
            guard arguments["session"] == nil || session != nil else { throw Failure.invalidAnswer }
            offset = arguments["offset"] as? Int ?? 0
            guard (0...sources.count).contains(offset) else { throw Failure.invalidAnswer }
            indices = try matches(terms: terms.sorted(), session: session)
            pageKey = try Self.json([session ?? -1, terms.sorted()] as [Any])
            if offset == 0 { searched = true }
        case "chronicle_read":
            guard let ids = arguments["ids"] as? [String], (1...3).contains(ids.count), arguments.count == 1 else {
                throw Failure.invalidAnswer
            }
            var window = Set<Int>()
            for id in ids {
                guard let center = seen[id] else { throw Failure.invalidAnswer }
                for i in max(0, center - 3)...min(sources.count - 1, center + 3)
                where sources[i].session == sources[center].session && sources[i].date == sources[center].date {
                    window.insert(i)
                }
            }
            indices = window.sorted()
        default: throw Failure.invalidAnswer
        }
        var items: [Object] = []
        var used = 0
        let capacity = min(14_000, Self.maxBytes - metrics.bytes) - 128
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        for i in indices.dropFirst(offset).prefix(name == "chronicle_search" ? 10 : 21) {
            let item = try encoder.encode(sources[i])
            guard used + item.count + 1 <= capacity else { break }
            used += item.count + 1
            if let row = try JSONSerialization.jsonObject(with: item) as? Object {
                items.append(row)
                seen[sources[i].id] = i
            }
        }
        let more = offset + items.count < indices.count
        if more && items.isEmpty { throw Failure.limit }
        var result: Object = ["sources": items, "total": indices.count]
        if let pageKey {
            pendingPages.remove(pageKey + ":\(offset)")
            if more {
                result["nextOffset"] = offset + items.count
                pendingPages.insert(pageKey + ":\(offset + items.count)")
            }
        } else if more { result["truncated"] = true }
        let text = try Self.json(result)
        guard metrics.bytes + text.utf8.count <= Self.maxBytes else { throw Failure.limit }
        metrics.bytes += text.utf8.count
        metrics.fragments = seen.count
        await progress(metrics)
        try await verify()
        return text
    }

    func finish(_ text: String) throws -> CampaignChronicle.Answer {
        let response = try Self.object(text)
        guard searched, let status = response["status"] as? String,
              let rows = response["facts"] as? [Object] else { throw Failure.invalidAnswer }
        if status == "incomplete" { throw Failure.limit }
        if status == "not_found", rows.isEmpty {
            guard pendingPages.isEmpty else { throw Failure.limit }
            return .init(facts: [])
        }
        guard status == "found", !rows.isEmpty else { throw Failure.invalidAnswer }
        var facts: [CampaignChronicle.Fact] = []
        for row in rows {
            guard let fact = (row["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !fact.isEmpty, fact.range(of: #"(?i)https?://|\[s\d+\]"#, options: .regularExpression) == nil,
                  let ids = row["sources"] as? [String], !ids.isEmpty else { throw Failure.invalidAnswer }
            var evidence: [CampaignChronicle.Source] = []
            for id in ids {
                guard let i = seen[id] else { throw Failure.invalidAnswer }
                if !evidence.contains(sources[i]) { evidence.append(sources[i]) }
            }
            if let i = facts.firstIndex(where: { $0.text.caseInsensitiveCompare(fact) == .orderedSame }) {
                for source in evidence where !facts[i].sources.contains(source) { facts[i].sources.append(source) }
            } else { facts.append(.init(text: fact, sources: evidence)) }
        }
        return .init(facts: facts)
    }
}
