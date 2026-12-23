import Foundation
import Security

/// Each question gets its own app-server and empty home. Never resolve a
/// user-supplied executable from PATH when forwarding an account credential.
enum CodexChronicle {
    typealias Object = ChronicleSearch.Object
    typealias Failure = CampaignChronicle.Failure

    private static let outputSchema: Object = [
        "type": "object", "additionalProperties": false, "required": ["status", "facts"],
        "properties": [
            "status": ["type": "string", "enum": ["found", "not_found", "incomplete"]] as Object,
            "facts": ["type": "array", "items": [
                "type": "object", "additionalProperties": false, "required": ["text", "sources"],
                "properties": ["text": ["type": "string"], "sources": ["type": "array", "items": ["type": "string"]] as Object]
            ] as Object] as Object
        ]
    ]

    static func executable() throws -> URL {
        let path = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
        let url = URL(fileURLWithPath: path)
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = #"anchor apple generic and certificate leaf[subject.OU] = "2DC432GLL2" and identifier "codex""#
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else { throw Failure.agent }
        return url
    }

    // Check isolation without sending credentials, a question or any part of the archive.
    static func probe(model: String) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try await execute(url: executable(), model: model, token: "probe", search: nil)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(12))
                throw Failure.agent
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    static func run(search: ChronicleSearch, provider: AIProvider) async throws -> CampaignChronicle.Answer {
        let url = try executable()
        let token = try await ChatGPTProvider.shared.chronicleToken(accountID: provider.providerID)
        return try await execute(url: url, model: provider.model, token: token, search: search)
    }

    static func execute(url: URL, model: String, token: String, search: ChronicleSearch?,
                        endpoint: String = "https://api.openai.com/v1") async throws -> CampaignChronicle.Answer {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: home) }
        let config = """
        model_provider = "tablescribe"
        [model_providers.tablescribe]
        name = "TableScribe"
        base_url = "\(endpoint)"
        env_key = "TABLESCRIBE_ACCESS_TOKEN"
        wire_api = "responses"
        supports_websockets = false
        """
        try config.write(to: home.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
        let child = Process()
        child.executableURL = url
        child.arguments = ["app-server", "--listen", "stdio://"]
        child.environment = ["PATH": "/usr/bin:/bin", "HOME": home.path, "CODEX_HOME": home.path,
                             "TMPDIR": home.path, "TABLESCRIBE_ACCESS_TOKEN": token]
        child.currentDirectoryURL = home
        let input = Pipe(), output = Pipe()
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        try await search?.verify()
        try Task.checkCancellation()
        try child.run()
        defer {
            try? input.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        func send(_ payload: Object) throws {
            var data = try JSONSerialization.data(withJSONObject: payload)
            data.append(10)
            try input.fileHandleForWriting.write(contentsOf: data)
        }
        let tools = ChronicleSearch.tools.map { $0.merging(["type": "function", "deferLoading": false]) { old, _ in old } }
        return try await withTaskCancellationHandler(operation: {
            try send(["id": 1, "method": "initialize", "params": [
                "clientInfo": ["name": "tablescribe", "version": "1"], "capabilities": ["experimentalApi": true]
            ] as Object])
            var threadID: String?
            var final: String?
            var requests = 0
            func startTurn(_ id: Int, thread: String, text: String) throws {
                final = nil
                try send(["id": id, "method": "turn/start", "params": [
                    "threadId": thread, "outputSchema": outputSchema, "input": [["type": "text", "text": text]]
                ] as Object])
            }
            for try await line in output.fileHandleForReading.bytes.lines {
                try Task.checkCancellation()
                guard line.utf8.count < 2_000_000,
                      let message = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object else { throw Failure.agent }
                if message["error"] != nil { throw threadID == nil ? Failure.agent : Failure.provider }
                let params = message["params"] as? Object ?? [:]
                if let method = message["method"] as? String {
                    if let id = message["id"] {
                        guard let search, method == "item/tool/call", let threadID,
                              params["threadId"] as? String == threadID else { throw Failure.agent }
                        let result: String
                        let success: Bool
                        do {
                            guard let tool = params["tool"] as? String, let args = params["arguments"] as? Object else {
                                throw Failure.invalidTool
                            }
                            result = try await search.call(tool, arguments: args)
                            success = true
                        } catch Failure.invalidTool {
                            result = try await search.correctTool()
                            success = false
                        }
                        try send(["id": id, "result": ["success": success, "contentItems": [["type": "inputText", "text": result]]] as Object])
                    } else if method == "item/completed", let item = params["item"] as? Object,
                              item["type"] as? String == "agentMessage" {
                        final = item["text"] as? String
                    } else if method == "thread/tokenUsage/updated" {
                        requests += 1
                        if requests > 12 { throw Failure.limit }
                    } else if method == "turn/completed" {
                        guard let search, let threadID, let turn = params["turn"] as? Object,
                              turn["status"] as? String == "completed" else { throw Failure.provider }
                        switch try await search.review(final ?? "") {
                        case .done(let answer): return answer
                        case .correct(let instruction):
                            try await search.verify()
                            try startTurn(4, thread: threadID, text: instruction)
                        }
                    } else if method == "error", params["willRetry"] as? Bool != true {
                        throw Failure.provider
                    }
                } else if let result = message["result"] as? Object {
                    switch message["id"] as? Int {
                    case 1:
                        try send(["method": "initialized"])
                        try send(["id": 2, "method": "thread/start", "params": [
                            "ephemeral": true, "isolatedDynamicTools": true, "environments": [],
                            "baseInstructions": CampaignChronicle.prompt, "model": model,
                            "developerInstructions": "Используй только два инструмента хроники. Заверши поиск в пределах 10 вызовов.",
                            "dynamicTools": tools
                        ] as Object])
                    case 2:
                        // Older Codex versions may ignore unknown options. Fail closed before sending the question.
                        guard result["isolatedDynamicTools"] as? Bool == true,
                              let thread = result["thread"] as? Object, thread["ephemeral"] as? Bool == true,
                              let id = thread["id"] as? String else { throw Failure.agent }
                        guard let search else { return .init(facts: []) }
                        threadID = id
                        try await search.verify()
                        try startTurn(3, thread: id, text: search.input)
                    default: break
                    }
                }
            }
            throw threadID == nil ? Failure.agent : Failure.provider
        }, onCancel: { if child.isRunning { child.terminate() } })
    }
}
