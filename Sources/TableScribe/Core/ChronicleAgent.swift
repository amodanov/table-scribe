import Foundation

enum ChronicleAgent {
    typealias Failure = CampaignChronicle.Failure
    typealias Answer = CampaignChronicle.Answer

    static let maxSteps = 6

    static func answer(question: String, scope: CampaignChronicle.Scope, sessions: [CampaignChronicle.Session],
                       provider: AIProvider, snapshot: ChronicleIndex.Snapshot? = nil,
                       dialogue: CodexChronicle.Dialogue = .init(), effort: String? = nil,
                       progress: @escaping @MainActor (ChronicleSearch.Metrics) -> Void = { _ in },
                       check: @escaping @MainActor () throws -> Void) async throws -> Answer {
        // A valid archive can contain only summaries, with no dialogue to cite.
        if !sessions.isEmpty && sessions.allSatisfy({ $0.fragments.isEmpty }) {
            try await check()
            return Answer(facts: [])
        }
        let search = try ChronicleSearch(question: question, sessions: sessions, scope: scope,
                                         nativeFiles: provider.kind == .chatgpt, prepared: snapshot?.archive,
                                         progress: progress, check: check)
        return try await withThrowingTaskGroup(of: Answer.self) { group in
            group.addTask {
                try await search.verify()
                if provider.kind == .chatgpt {
                    guard let snapshot else { throw Failure.invalidNote }
                    return try await dialogue.run(search: search, provider: provider, snapshot: snapshot, effort: effort)
                }
                do {
                    return try await runSteps(search: search) { system, input in
                        try await AIClient.chronicleStep(provider: provider, system: system, text: input)
                    }
                } catch Failure.limit {
                    return try await search.finishAtLimit { system, input in
                        return try await AIClient.chronicleStep(provider: provider, system: system, text: input)
                    }
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 120_000_000_000)
                throw Failure.timeout
            }
            defer { group.cancelAll() }
            do {
                guard let answer = try await group.next() else { throw CancellationError() }
                return answer
            } catch {
                group.cancelAll()
                return try await search.recover(error)
            }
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
        var remaining = maxSteps
        while true {
            try await search.verify()
            let payload = try ChronicleSearch.json(["request": request, "history": history, "remaining": remaining] as ChronicleSearch.Object)
            let response = try await generate(system, payload)
            try await search.verify()
            if let value = try? ChronicleSearch.object(response), let name = value["tool"] as? String {
                guard remaining > 0 else { throw Failure.limit }
                remaining -= 1
                do {
                    guard let args = value["arguments"] as? ChronicleSearch.Object else { throw Failure.invalidTool }
                    let result = try await search.call(name, arguments: args, remainingSteps: remaining)
                    history.append(["tool": name, "arguments": args, "result": try ChronicleSearch.object(result)])
                } catch Failure.invalidTool {
                    history.append(["error": try await search.correctTool()])
                }
            } else {
                switch try await search.review(response) {
                case .done(let answer): return answer
                case .correct(let instruction):
                    if await search.requiresFinalAnswer { remaining = 0 }
                    var feedback: ChronicleSearch.Object = ["error": instruction]
                    if let previous = try? ChronicleSearch.object(response) { feedback["previousAnswer"] = previous }
                    history.append(feedback)
                }
            }
        }
    }
}
