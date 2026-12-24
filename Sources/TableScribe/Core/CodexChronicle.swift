import Foundation
import Security
import AppKit

/// Each chat gets its own app-server and empty home. Never resolve a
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

    struct Reasoning: Equatable {
        let levels: [String]
        let standard: String

        init?(model: String, result: Object) {
            guard let list = result["data"] as? [Object],
                  let item = list.first(where: { $0["model"] as? String == model || $0["id"] as? String == model }),
                  let choices = item["supportedReasoningEfforts"] as? [Object] else { return nil }
            let values = choices.compactMap { $0["reasoningEffort"] as? String }.filter { !$0.isEmpty }
            guard let first = values.first else { return nil }
            levels = values
            standard = (item["defaultReasoningEffort"] as? String).flatMap { values.contains($0) ? $0 : nil } ?? first
        }

        func selection(_ value: String?) -> String {
            value.flatMap { levels.contains($0) ? $0 : nil } ?? standard
        }

        static func title(_ level: String) -> String {
            ["none": "Без рассуждений", "minimal": "Минимальный", "low": "Низкий", "medium": "Средний",
             "high": "Высокий", "xhigh": "Очень высокий", "max": "Максимальный",
             "ultra": "Ультра", "persistent": "Непрерывный"][level] ?? level.capitalized
        }
    }

    static func probe(model: String) async throws -> Reasoning? {
        try await withThrowingTaskGroup(of: Reasoning?.self) { group in
            group.addTask {
                let server = try Server(url: executable(), model: model, token: "probe", endpoint: endpoint)
                defer { server.close() }
                return try await server.connect(discover: true)
            }
            group.addTask {
                try await Task.sleep(for: .seconds(20))
                throw Failure.agent
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }

    private static let endpoint = "https://api.openai.com/v1"

    /// Owned by the campaign's chat, independently of panel visibility.
    actor Dialogue {
        private var server: Server?
        private var campaign: UUID?
        private var profile: AIProvider?
        private var busy = false

        func reset() {
            server?.close()
            server = nil
        }

        func run(search: ChronicleSearch, provider: AIProvider, snapshot: ChronicleIndex.Snapshot,
                 effort: String?) async throws -> CampaignChronicle.Answer {
            let token = try await ChatGPTProvider.shared.chronicleToken(accountID: provider.providerID)
            try await search.verify()
            if profile != provider { reset(); profile = provider }
            return try await ask(url: executable(), model: provider.model, token: token, search: search,
                                 snapshot: snapshot, effort: effort)
        }

        func ask(url: URL, model: String, token: String, search: ChronicleSearch, snapshot: ChronicleIndex.Snapshot,
                 effort: String? = nil, endpoint: String = CodexChronicle.endpoint) async throws -> CampaignChronicle.Answer {
            guard !busy, search.archive?.campaignID == snapshot.archive.campaignID else { throw Failure.agent }
            busy = true
            defer { busy = false }
            try await search.verify()
            if campaign != snapshot.archive.campaignID || server?.matches(model, token) != true {
                reset()
                campaign = snapshot.archive.campaignID
            }
            do {
                if server == nil {
                    let next = try Server(url: url, model: model, token: token, endpoint: endpoint)
                    server = next
                    _ = try await next.connect(discover: false)
                }
                guard let server else { throw CancellationError() }
                return try await server.answer(search: search, snapshot: snapshot, effort: effort)
            } catch let error as Failure where error == .invalidSource || error == .invalidAnswer || error == .noOriginals {
                // A citation error after a completed turn leaves the dialogue usable.
                throw error
            } catch {
                reset()
                throw error
            }
        }
    }

    #if TABLE_SCRIBE_TEST_BUILD
    static func execute(url: URL, model: String, token: String, search: ChronicleSearch?,
                        endpoint: String = CodexChronicle.endpoint) async throws -> CampaignChronicle.Answer {
        guard let search, let archive = search.archive else { throw Failure.invalidNote }
        let snapshot = try await ChronicleIndex.shared.snapshot(archive)
        return try await Dialogue().ask(url: url, model: model, token: token, search: search, snapshot: snapshot, endpoint: endpoint)
    }
    #endif

    /// A single reader drains stdout even between questions. Only one turn can
    /// be in flight, including any correction requested by the citation check.
    private final class Server {
        let root: URL
        let workspace: URL
        let model: String
        let child = Process()
        let input = Pipe()
        let output = Pipe()
        private let events: AsyncThrowingStream<String, Error>
        private var threadID: String?
        private var request = 10
        private var totalTokens = 0
        private var revision: String?
        private var exitObserver: NSObjectProtocol?
        private let closeLock = NSLock()
        private var closed = false

        init(url: URL, model: String, token: String, endpoint: String) throws {
            self.model = model
            let files = FileManager.default
            root = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
            try files.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let cleanup = root
            var started = false
            defer { if !started { try? files.removeItem(at: cleanup) } }
            let home = root.appendingPathComponent("home", isDirectory: true)
            workspace = root.appendingPathComponent("campaign", isDirectory: true)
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
            child.executableURL = url
            child.arguments = ["app-server", "--listen", "stdio://"]
            child.environment = ["PATH": path, "HOME": home.path, "CODEX_HOME": home.path,
                                 "TMPDIR": home.path, "TABLESCRIBE_ACCESS_TOKEN": token]
            child.currentDirectoryURL = workspace
            child.standardInput = input
            child.standardOutput = output
            child.standardError = FileHandle.nullDevice
            let handle = output.fileHandleForReading
            events = AsyncThrowingStream { stream in
                Task.detached {
                    do {
                        for try await line in handle.bytes.lines {
                            guard line.utf8.count < 2_000_000 else { throw Failure.agent }
                            if case .terminated = stream.yield(line) { break }
                        }
                        stream.finish()
                    } catch { stream.finish(throwing: error) }
                }
            }
            try child.run()
            started = true
            exitObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                object: nil, queue: nil) { [weak self] _ in self?.close() }
        }

        deinit {
            if let exitObserver { NotificationCenter.default.removeObserver(exitObserver) }
            close()
        }

        func matches(_ model: String, _ token: String) -> Bool {
            child.isRunning && self.model == model && child.environment?["TABLESCRIBE_ACCESS_TOKEN"] == token
        }

        func close() {
            closeLock.lock()
            defer { closeLock.unlock() }
            guard !closed else { return }
            closed = true
            try? input.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
            try? FileManager.default.removeItem(at: root)
        }

        private func send(_ payload: Object) throws {
            try Task.checkCancellation()
            var data = try JSONSerialization.data(withJSONObject: payload)
            data.append(10)
            guard child.isRunning else { throw Failure.agent }
            try input.fileHandleForWriting.write(contentsOf: data)
        }

        private func message(_ line: String) throws -> Object {
            try Task.checkCancellation()
            guard let object = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? Object,
                  object["method"] == nil || object["id"] == nil else { throw Failure.agent }
            if let params = object["params"] as? Object, let id = params["threadId"] as? String,
               let threadID, id != threadID { throw Failure.agent }
            return object
        }

        private func rpc(_ id: Int, _ method: String, _ params: Object) async throws -> Object {
            try send(["id": id, "method": method, "params": params])
            for try await line in events {
                let event = try message(line)
                guard event["id"] as? Int == id else { continue }
                guard let result = event["result"] as? Object else { throw Failure.agent }
                return result
            }
            throw Failure.agent
        }

        func connect(discover: Bool) async throws -> Reasoning? {
            try await withTaskCancellationHandler(operation: {
                _ = try await rpc(1, "initialize", [
                    "clientInfo": ["name": "tablescribe", "version": "1"], "capabilities": ["experimentalApi": true]
                ])
                try send(["method": "initialized"])
                let result = try await rpc(2, "thread/start", [
                    "ephemeral": true, "approvalPolicy": "never", "permissions": "chronicle",
                    "cwd": workspace.path, "runtimeWorkspaceRoots": [workspace.path],
                    "model": model, "baseInstructions": CodexArchive.prompt
                ])
                guard result["approvalPolicy"] as? String == "never",
                      result["cwd"] as? String == workspace.path,
                      result["runtimeWorkspaceRoots"] as? [String] == [workspace.path],
                      let profile = result["activePermissionProfile"] as? Object,
                      profile["id"] as? String == "chronicle",
                      let sandbox = result["sandbox"] as? Object,
                      sandbox["type"] as? String == "readOnly", sandbox["networkAccess"] as? Bool == false,
                      let thread = result["thread"] as? Object, thread["ephemeral"] as? Bool == true,
                      let id = thread["id"] as? String else { throw Failure.agent }
                threadID = id
                let probe = try await rpc(5, "command/exec", [
                    "cwd": workspace.path, "permissionProfile": "chronicle", "timeoutMs": 5000,
                    "command": ["/bin/sh", "-c", sandboxCheck]
                ])
                guard probe["exitCode"] as? Int == 0, probe["stdout"] as? String == "verified" else { throw Failure.agent }
                try FileManager.default.removeItem(at: workspace.appendingPathComponent(".probe"))
                guard discover else { return nil }
                // Older servers can answer questions without advertising effort choices.
                let models = try? await rpc(6, "model/list", ["includeHidden": true])
                try Task.checkCancellation()
                return models.flatMap { Reasoning(model: model, result: $0) }
            }, onCancel: { [child] in if child.isRunning { child.terminate() } })
        }

        func answer(search: ChronicleSearch, snapshot: ChronicleIndex.Snapshot,
                    effort: String?) async throws -> CampaignChronicle.Answer {
            guard let threadID else { throw Failure.agent }
            try await search.verify()
            await search.recordIndex(snapshot.stats)
            guard snapshot.stats.rows > 0 else { throw Failure.noOriginals }
            if revision != snapshot.revision {
                try snapshot.data.write(to: workspace.appendingPathComponent(ChronicleIndex.filename), options: .atomic)
                revision = snapshot.revision
            }
            let startTokens = totalTokens
            var final: String?
            func startTurn(_ text: String) throws {
                final = nil
                request += 1
                var params: Object = ["threadId": threadID, "outputSchema": outputSchema,
                                      "input": [["type": "text", "text": text]]]
                if let effort { params["effort"] = effort }
                try send(["id": request, "method": "turn/start", "params": params])
            }
            try startTurn(search.input)
            for try await line in events {
                let event = try message(line)
                if event["error"] != nil { throw Failure.provider }
                let params = event["params"] as? Object ?? [:]
                switch event["method"] as? String {
                case "item/completed":
                    guard let item = params["item"] as? Object else { continue }
                    switch item["type"] as? String {
                    case "commandExecution":
                        let bytes = (item["aggregatedOutput"] as? String)?.utf8.count ?? 0
                        let success = item["status"] as? String == "completed" && item["exitCode"] as? Int == 0
                        try await search.recordCommand(outputBytes: bytes, succeeded: success)
                    case "agentMessage": final = item["text"] as? String
                    default: break
                    }
                case "thread/tokenUsage/updated":
                    if let usage = params["tokenUsage"] as? Object, let total = usage["total"] as? Object,
                       let tokens = total["totalTokens"] as? Int, tokens >= 0 {
                        totalTokens = tokens
                        try await search.recordUsage(tokens >= startTokens ? tokens - startTokens : tokens)
                    }
                case "turn/completed":
                    guard let turn = params["turn"] as? Object, turn["status"] as? String == "completed" else {
                        throw Failure.provider
                    }
                    switch try await search.review(final ?? "") {
                    case .done(let answer): return answer
                    case .correct(let instruction):
                        try await search.verify()
                        try startTurn(instruction)
                    }
                case "error" where params["willRetry"] as? Bool != true: throw Failure.provider
                default: break
                }
            }
            try Task.checkCancellation()
            throw Failure.provider
        }
    }
}
