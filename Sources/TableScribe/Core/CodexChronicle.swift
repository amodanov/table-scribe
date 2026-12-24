import Foundation
import Security

/// Each question gets its own app-server and empty home. Never resolve a
/// user-supplied executable from PATH when forwarding an account credential.
enum CodexChronicle {
    typealias Object = ChronicleSearch.Object
    typealias Failure = CampaignChronicle.Failure

    // Check cumulative model usage, not the number of notifications or commands.
    static let maxTokens = 256_000
    private static let rgDirectory = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/codex-path"

    private static let citationSchema: Object = [
        "type": "object", "additionalProperties": false,
        "required": ["session", "startLine", "endLine", "quote"],
        "properties": [
            "session": ["type": "string"], "startLine": ["type": "integer"],
            "endLine": ["type": "integer"], "quote": ["type": "string"]
        ]
    ]
    private static let outputSchema: Object = [
        "type": "object", "additionalProperties": false, "required": ["status", "facts"],
        "properties": [
            "status": ["type": "string", "enum": ["found", "not_found", "incomplete"]] as Object,
            "facts": ["type": "array", "items": [
                "type": "object", "additionalProperties": false, "required": ["text", "sources"],
                "properties": ["text": ["type": "string"], "sources": ["type": "array", "items": citationSchema] as Object]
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

    // Test the effective policy before writing any campaign data. Check actual
    // file access, since a plain read-only sandbox can read unrelated folders.
    private static let sandboxCheck = """
    set -e
    test -z "${TABLESCRIBE_ACCESS_TOKEN:-}"
    rg -q ready .probe
    sqlite3 :memory: "CREATE VIRTUAL TABLE check_fts USING fts5(text)"
    if cat ../outside >/dev/null 2>&1; then exit 2; fi
    if ( : > .probe-write ) 2>/dev/null; then exit 3; fi
    printf verified
    """

    // Check isolation without sending credentials, a question or any part of the archive.
    static func probe(model: String) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try await execute(url: executable(), model: model, token: "probe", search: nil)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(20))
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
        let root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: root) }
        let home = root.appendingPathComponent("home", isDirectory: true)
        let workspace = root.appendingPathComponent("campaign", isDirectory: true)
        try files.createDirectory(at: home, withIntermediateDirectories: false)
        try files.createDirectory(at: workspace, withIntermediateDirectories: false)
        let marker = workspace.appendingPathComponent(".probe")
        try Data("ready".utf8).write(to: marker)
        try Data("private".utf8).write(to: root.appendingPathComponent("outside"))
        let path = rgDirectory + ":/usr/bin:/bin"
        let config = """
        model_provider = "tablescribe"
        approval_policy = "never"
        default_permissions = "chronicle"
        web_search = "disabled"
        allow_login_shell = false
        project_doc_max_bytes = 0

        [permissions.chronicle.filesystem]
        ":minimal" = "read"
        ":workspace_roots" = "read"
        "\(rgDirectory)" = "read"
        [permissions.chronicle.network]
        enabled = false

        [shell_environment_policy]
        inherit = "none"
        [shell_environment_policy.set]
        PATH = "\(path)"
        [features]
        apps = false
        plugins = false
        computer_use = false
        image_generation = false
        view_image = false
        shell_snapshot = false
        [agents]
        enabled = false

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
        child.environment = ["PATH": path, "HOME": home.path, "CODEX_HOME": home.path,
                             "TMPDIR": home.path, "TABLESCRIBE_ACCESS_TOKEN": token]
        child.currentDirectoryURL = workspace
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
        return try await withTaskCancellationHandler(operation: {
            try send(["id": 1, "method": "initialize", "params": [
                "clientInfo": ["name": "tablescribe", "version": "1"], "capabilities": ["experimentalApi": true]
            ] as Object])
            var threadID: String?
            var final: String?
            var verified = false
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
                if message["error"] != nil { throw verified ? Failure.provider : Failure.agent }
                let params = message["params"] as? Object ?? [:]
                if let method = message["method"] as? String {
                    // No dynamic tools, external approvals or permission upgrades.
                    guard message["id"] == nil else { throw Failure.agent }
                    if let id = params["threadId"] as? String, let threadID, id != threadID { throw Failure.agent }
                    if method == "item/completed", let item = params["item"] as? Object {
                        guard verified, let search else { throw Failure.agent }
                        switch item["type"] as? String {
                        case "commandExecution":
                            let bytes = (item["aggregatedOutput"] as? String)?.utf8.count ?? 0
                            let success = item["status"] as? String == "completed" && item["exitCode"] as? Int == 0
                            try await search.recordCommand(outputBytes: bytes, succeeded: success)
                        case "agentMessage": final = item["text"] as? String
                        default: break
                        }
                    } else if method == "thread/tokenUsage/updated", let search,
                              let usage = params["tokenUsage"] as? Object, let total = usage["total"] as? Object,
                              let tokens = total["totalTokens"] as? Int {
                        try await search.recordUsage(tokens)
                    } else if method == "turn/completed" {
                        guard verified, let search, let threadID, let turn = params["turn"] as? Object,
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
                            "ephemeral": true, "approvalPolicy": "never", "permissions": "chronicle",
                            "cwd": workspace.path, "runtimeWorkspaceRoots": [workspace.path],
                            "model": model, "baseInstructions": CodexArchive.prompt
                        ] as Object])
                    case 2:
                        guard threadID == nil, result["approvalPolicy"] as? String == "never",
                              result["cwd"] as? String == workspace.path,
                              result["runtimeWorkspaceRoots"] as? [String] == [workspace.path],
                              let profile = result["activePermissionProfile"] as? Object,
                              profile["id"] as? String == "chronicle",
                              let sandbox = result["sandbox"] as? Object,
                              sandbox["type"] as? String == "readOnly", sandbox["networkAccess"] as? Bool == false,
                              let thread = result["thread"] as? Object, thread["ephemeral"] as? Bool == true,
                              let id = thread["id"] as? String else { throw Failure.agent }
                        threadID = id
                        try send(["id": 5, "method": "command/exec", "params": [
                            "cwd": workspace.path, "permissionProfile": "chronicle", "timeoutMs": 5000,
                            "command": ["/bin/sh", "-c", sandboxCheck]
                        ] as Object])
                    case 5:
                        guard !verified, let threadID, result["exitCode"] as? Int == 0,
                              result["stdout"] as? String == "verified" else { throw Failure.agent }
                        verified = true
                        guard let search else { return .init(facts: []) }
                        guard let archive = search.archive else { throw Failure.agent }
                        try await search.verify()
                        try files.removeItem(at: marker)
                        let stats = try await ChronicleIndex.shared.prepare(archive, workspace: workspace)
                        await search.recordIndex(stats)
                        guard stats.rows > 0 else { throw Failure.noOriginals }
                        try await search.verify()
                        try startTurn(3, thread: threadID, text: search.input)
                    default: break
                    }
                }
            }
            throw threadID == nil ? Failure.agent : Failure.provider
        }, onCancel: { if child.isRunning { child.terminate() } })
    }
}
