import Foundation

enum ChronicleAgent {
    typealias Failure = CampaignChronicle.Failure
    typealias Answer = CampaignChronicle.Answer

    static let maxSteps = 6

    static func answer(question: String, scope: CampaignChronicle.Scope, sessions: [CampaignChronicle.Session],
                       provider: AIProvider, progress: @escaping @MainActor (ChronicleSearch.Metrics) -> Void = { _ in },
                       check: @escaping @MainActor () throws -> Void) async throws -> Answer {
        // A valid archive can contain only summaries, with no dialogue to cite.
        if !sessions.isEmpty && sessions.allSatisfy({ $0.fragments.isEmpty }) {
            try await check()
            return Answer(facts: [])
        }
        return try await withThrowingTaskGroup(of: Answer.self) { group in
            group.addTask {
                let search = try ChronicleSearch(question: question, sessions: sessions, scope: scope, progress: progress, check: check)
                try await search.verify()
                if provider.kind == .chatgpt {
                    return try await CodexChronicle.run(search: search, provider: provider)
                }
                return try await runSteps(search: search) { system, input in
                    try await AIClient.chronicleStep(provider: provider, system: system, text: input)
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 120_000_000_000)
                throw Failure.timeout
            }
            defer { group.cancelAll() }
            guard let answer = try await group.next() else { throw CancellationError() }
            return answer
        }
    }

    // OpenCode's stateless endpoint does not expose a workspace, shell, plugins
    // or persistent conversation. TableScribe owns the entire tool lifecycle.
    static func runSteps(search: ChronicleSearch, generate: (String, String) async throws -> String) async throws -> Answer {
        let system = CampaignChronicle.prompt + """

        Для вызова инструмента вместо ответа верни один JSON-объект вида {"tool":"chronicle_search","arguments":{"terms":["маяк","lighthouse"]}} или {"tool":"chronicle_read","arguments":{"ids":["s1"]}}. Результаты поступят в history. Не повторяй выполненные вызовы. Учитывай оставшееся число запросов remaining. Когда remaining равно 0, дай итоговый ответ.
        """ + (try ChronicleSearch.json(ChronicleSearch.tools))
        var history: [ChronicleSearch.Object] = []
        let request = try ChronicleSearch.object(search.input)
        var corrected = false
        for remaining in (0...maxSteps).reversed() {
            try await search.verify()
            let payload = try ChronicleSearch.json(["request": request, "history": history, "remaining": remaining] as ChronicleSearch.Object)
            let response = try await generate(system, payload)
            try await search.verify()
            do {
                let value = try ChronicleSearch.object(response)
                if let name = value["tool"] as? String, let args = value["arguments"] as? ChronicleSearch.Object {
                    guard remaining > 0 else { throw Failure.limit }
                    let result = try await search.call(name, arguments: args)
                    history.append(["tool": name, "arguments": args, "result": try ChronicleSearch.object(result)])
                } else {
                    return try await search.finish(response)
                }
            } catch Failure.invalidAnswer where !corrected && remaining > 0 {
                history.append(["error": "Проверь формат JSON и id источников. Сначала выполни поиск."])
                corrected = true
            }
        }
        throw Failure.limit
    }
}
