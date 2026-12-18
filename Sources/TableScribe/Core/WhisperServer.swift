import AppKit
import Darwin

protocol LiveWhisperEngine: AnyObject {
    func prepare(_ completion: @escaping (Bool) -> Void)
    func recognize(_ pcm: Data, language: String, prompt: String,
                   completion: @escaping (Result<String, Error>) -> Void)
}

/// Локальный сервер, который держит модель загруженной до завершения сессии.
final class WhisperServer: LiveWhisperEngine {
    private struct Response: Decodable { let text: String }
    private let modelPath: String
    private let session: URLSession
    private var process: Process?
    private var endpoint: URL?
    private var waiters: [(Bool) -> Void] = []
    private var terminationObserver: NSObjectProtocol?
    private var retryAfter: TimeInterval = 0

    init(modelPath: String) {
        self.modelPath = modelPath
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.httpMaximumConnectionsPerHost = 1
        session = URLSession(configuration: config)
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.terminate() }
    }

    func prepare(_ completion: @escaping (Bool) -> Void) {
        if endpoint != nil, process?.isRunning == true { completion(true); return }
        guard ProcessInfo.processInfo.systemUptime >= retryAfter else { completion(false); return }
        endpoint = nil
        waiters.append(completion)
        if waiters.count == 1 { launch(cpu: false) }
    }

    private func launch(cpu: Bool) {
        guard let server = WhisperModelStore.bundledServer, let port = Self.availablePort() else {
            prepared(false)
            return
        }
        let prefix = "/" + UUID().uuidString
        guard let url = URL(string: "http://127.0.0.1:\(port)\(prefix)/") else {
            prepared(false)
            return
        }
        let child = Process()
        child.executableURL = server
        child.arguments = ["--host", "127.0.0.1", "--port", String(port), "--request-path", prefix,
                           "-m", modelPath, "-t", "4"] + (cpu ? ["-ng"] : [])
        if let model = WhisperModelStore.bundledVAD,
           FileManager.default.fileExists(atPath: model.path) {
            child.arguments? += ["--vad", "-vm", model.path, "-vspd", String(DiscordSpeechLevel.minimumDurationMilliseconds)]
        }
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        do {
            try child.run()
            process = child
            poll(child, at: url, until: ProcessInfo.processInfo.systemUptime + 30, cpu: cpu)
        } catch { prepared(false) }
    }

    private func poll(_ child: Process, at url: URL, until deadline: TimeInterval, cpu: Bool) {
        guard child === process else { return }
        guard child.isRunning, ProcessInfo.processInfo.systemUptime < deadline else {
            if child.isRunning { child.terminate() }
            process = nil
            if cpu { prepared(false) } else { launch(cpu: true) }
            return
        }
        session.dataTask(with: URLRequest(url: url, timeoutInterval: 1)) { [weak self] _, response, _ in
            DispatchQueue.main.async {
                guard let self, self.process === child else { return }
                if child.isRunning, (response as? HTTPURLResponse)?.statusCode == 200 {
                    self.endpoint = url
                    self.prepared(true)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        self?.poll(child, at: url, until: deadline, cpu: cpu)
                    }
                }
            }
        }.resume()
    }

    private func prepared(_ ready: Bool) {
        if !ready { retryAfter = ProcessInfo.processInfo.systemUptime + 10 }
        let callbacks = waiters
        waiters.removeAll()
        callbacks.forEach { $0(ready) }
    }

    func recognize(_ pcm: Data, language: String, prompt: String,
                   completion: @escaping (Result<String, Error>) -> Void) {
        guard let endpoint else { completion(.failure(URLError(.cannotConnectToHost))); return }
        let boundary = "TableScribe-" + UUID().uuidString
        var body = Data()
        let fields = [
            ("language", language), ("response_format", "json"), ("translate", "false"),
            ("temperature", "0"), ("temperature_inc", "0"), ("no_timestamps", "true"),
            ("beam_size", "5"), ("best_of", "5"), ("suppress_nst", "true")
        ] + (prompt.isEmpty ? [] : [("prompt", prompt)])
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(PCM16Wave.wav(pcm: pcm + Data(count: 8_000)))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: endpoint.appendingPathComponent("inference"), timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        session.dataTask(with: request) { data, response, error in
            let result = Result {
                if let error { throw error }
                guard (response as? HTTPURLResponse)?.statusCode == 200, let data else { throw URLError(.badServerResponse) }
                return try JSONDecoder().decode(Response.self, from: data).text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            DispatchQueue.main.async { completion(result) }
        }.resume()
    }

    private static func availablePort() -> UInt16? {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return nil }
        defer { Darwin.close(socket) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        return withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                guard Darwin.bind(socket, raw, length) == 0, getsockname(socket, raw, &length) == 0 else { return nil }
                return UInt16(bigEndian: raw.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_port })
            }
        }
    }

    deinit {
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        terminate()
    }

    private func terminate() {
        session.invalidateAndCancel()
        if process?.isRunning == true { process?.terminate() }
    }
}
