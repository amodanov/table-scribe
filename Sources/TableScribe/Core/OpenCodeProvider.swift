import Foundation

enum OpenCodeProvider {
    enum Failure: LocalizedError {
        case missing, start, models, model, variant, credentials, response(Int)

        var errorDescription: String? {
            switch self {
            case .missing: return "Установите OpenCode 2 или OpenCode.app."
            case .start: return "Не удалось запустить локальный OpenCode."
            case .models: return "OpenCode не вернул список моделей."
            case .model, .variant: return "Модель недоступна в OpenCode. Проверьте провайдера и модель."
            case .credentials: return "Проверьте подключение выбранного провайдера в OpenCode."
            case .response(let status): return "OpenCode вернул HTTP \(status)."
            }
        }
    }

    static func generate(provider: AIProvider, system: String, text: String, recordUsage: Bool = false) async throws -> String {
        let prompt = system + "\n\n<text>" + text + "</text>"
        func generateText(_ model: [String: String]) async throws -> Data {
            let body = try JSONSerialization.data(withJSONObject: ["prompt": prompt, "model": model])
            let path = "/api/experimental/generate/text"
            do { return try await request(path, body: body) }
            catch Failure.model {
                // On cold start the model catalog may be ready before the generation service.
                guard try await models().contains(where: { $0.id == provider.model && $0.providerID == provider.providerID })
                else { throw Failure.model }
                try await Task.sleep(nanoseconds: 600_000_000)
                return try await request(path, body: body)
            }
        }
        let result: Data
        do {
            result = try await generateText(["providerID": provider.providerID, "id": provider.model, "variant": "none"])
        } catch Failure.variant {
            // Some OpenCode 2 models expose only named reasoning variants.
            try Task.checkCancellation()
            result = try await generateText(["providerID": provider.providerID, "id": provider.model])
        }
        let json = try JSONSerialization.jsonObject(with: result) as? [String: Any]
        let payload = json?["data"] as? [String: Any] ?? json
        guard let answer = payload?["text"] as? String,
              !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIClient.AIError.emptyAnswer
        }
        if recordUsage { AIClient.logArchiveUsage(payload?["usage"] ?? json?["usage"]) }
        return answer
    }

    static func models() async throws -> [ProviderModel] {
        for attempt in 0...4 {
            let entries = try await loadModels()
            if !entries.isEmpty || attempt == 4 { return entries }
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        return []
    }

    private static func loadModels() async throws -> [ProviderModel] {
        let result = try await request("/api/model")
        let json = try JSONSerialization.jsonObject(with: result)
        let object = json as? [String: Any]
        let payload = object?["data"] ?? json
        let entries = (payload as? [[String: Any]]) ?? ((payload as? [String: Any])?["models"] as? [[String: Any]])
        guard let entries else { throw Failure.models }
        return entries.compactMap { model in
            guard model["enabled"] as? Bool != false,
                  let id = model["id"] as? String,
                  let provider = model["providerID"] as? String else { return nil }
            let name = model["name"] as? String ?? id
            return ProviderModel(id: id, title: "\(provider) / \(name)", providerID: provider)
        }
    }

    private static func request(_ path: String, body: Data? = nil) async throws -> Data {
        let server = try await LocalOpenCode.shared.connection()
        var request = URLRequest(url: server.url.appending(path: path))
        if body == nil {
            request.timeoutInterval = 12
            request.cachePolicy = .reloadIgnoringLocalCacheData
        }
        request.setValue("Basic " + Data("opencode:\(server.password)".utf8).base64EncodedString(),
                         forHTTPHeaderField: "Authorization")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let (data, response) = try await session.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        if statusCode == 413 || (statusCode >= 400 && AIClient.isContextErrorResponse(String(decoding: data, as: UTF8.self))) {
            throw AIClient.AIError.contextLimit
        }
        switch statusCode {
        case 200...299: return data
        case 400 where (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["field"] as? String == "model.variant":
            throw Failure.variant
        case 404, 422: throw Failure.model
        case 401, 403, 502: throw Failure.credentials
        case let status: throw Failure.response(status)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 120
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: ProviderNoRedirects(), delegateQueue: nil)
    }()

    static func stop() { OpenCodeChild.active.stop() }
}

private actor LocalOpenCode {
    static let shared = LocalOpenCode()

    struct Connection {
        let url: URL
        let password: String
        let process: Process
    }

    private var running: Connection?
    private var startup: Task<Connection, Error>?

    func connection() async throws -> Connection {
        if let running, running.process.isRunning { return running }
        if let startup { return try await startup.value }
        let startup = Task.detached { try await OpenCodeChild.launch() }
        self.startup = startup
        defer { self.startup = nil }
        let result = try await startup.value
        running = result
        return result
    }
}

private final class OpenCodeChild {
    static let active = OpenCodeChild()
    private let lock = NSLock()
    private var child: Process?
    private var stopping = false

    static func launch() async throws -> LocalOpenCode.Connection {
        let paths = OpenCodeLocator.archiveCandidates()
        guard !paths.isEmpty else { throw OpenCodeProvider.Failure.missing }

        let environment = OpenCodeLocator.environment
        var executable: String?
        for path in paths {
            guard let version = try? await command(path, arguments: ["--version"], environment: environment),
                  version.range(of: #"(?m)^(?:opencode v?)?(?:[2-9]|[1-9][0-9]+)\.[0-9]+\.[0-9]+"#,
                                options: .regularExpression) != nil else { continue }
            executable = path
            break
        }
        guard let executable else { throw OpenCodeProvider.Failure.missing }

        let password = UUID().uuidString + UUID().uuidString
        var serverEnvironment = environment
        serverEnvironment["OPENCODE_PASSWORD"] = password
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["serve", "--hostname", "127.0.0.1", "--port", "0"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.environment = serverEnvironment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let startup = AsyncThrowingStream<URL, Error>.makeStream()
        let parser = ServerPortParser(continuation: startup.continuation)
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                startup.continuation.finish(throwing: OpenCodeProvider.Failure.start)
            } else {
                parser.append(data)
            }
        }
        do {
            try active.start(process)
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                startup.continuation.finish(throwing: OpenCodeProvider.Failure.start)
            }
            var iterator = startup.stream.makeAsyncIterator()
            guard let url = try await iterator.next() else { throw OpenCodeProvider.Failure.start }
            return LocalOpenCode.Connection(url: url, password: password, process: process)
        } catch {
            if process.isRunning { process.terminate() }
            output.fileHandleForReading.readabilityHandler = nil
            throw error
        }
    }

    private static func command(_ path: String, arguments: [String], environment: [String: String]) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let lines = AsyncThrowingStream<String, Error>.makeStream()
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                lines.continuation.finish()
            } else {
                lines.continuation.yield(String(decoding: data, as: UTF8.self))
            }
        }
        defer {
            output.fileHandleForReading.readabilityHandler = nil
            if process.isRunning { process.terminate() }
        }
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
            lines.continuation.finish(throwing: OpenCodeProvider.Failure.start)
        }
        var result = ""
        for try await chunk in lines.stream {
            result += chunk
            guard result.utf8.count < 8192 else { throw OpenCodeProvider.Failure.start }
        }
        return result
    }

    private func start(_ process: Process) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !stopping else { throw CancellationError() }
        try process.run()
        child = process
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        stopping = true
        if let child, child.isRunning { child.terminate() }
    }

    private final class ServerPortParser {
        private let continuation: AsyncThrowingStream<URL, Error>.Continuation
        private var pending = Data()
        private var ready = false

        init(continuation: AsyncThrowingStream<URL, Error>.Continuation) {
            self.continuation = continuation
        }

        func append(_ data: Data) {
            guard !ready else { return }
            pending.append(data)
            while let newline = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[..<newline], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                pending.removeSubrange(...newline)
                guard let range = line.range(of: "server listening on "),
                      let address = URLComponents(string: String(line[range.upperBound...])),
                      address.scheme == "http", address.host == "127.0.0.1",
                      let port = address.port, UInt16(exactly: port) != nil, port > 0,
                      let url = URL(string: "http://127.0.0.1:\(port)") else { continue }
                ready = true
                continuation.yield(url)
                continuation.finish()
                pending.removeAll()
                return
            }
            if pending.count > 16_384 { pending.removeAll() }
        }
    }
}
