import Foundation

enum FluidModelStore {
    static func directory(for model: FluidModel) -> URL {
        Paths.support.appendingPathComponent("models/\(model.rawValue)", isDirectory: true)
    }
    static var executable: URL? {
        let url = Bundle.main.resourceURL?.appendingPathComponent("TableScribeASR")
        return url.flatMap { FileManager.default.isExecutableFile(atPath: $0.path) ? $0 : nil }
    }
    static var supported: Bool { RecognitionTechnology.fluidAudio.isSupported }
    static func installed(_ model: FluidModel) -> Bool {
        let directory = directory(for: model).resolvingSymlinksInPath()
        guard let path = try? String(contentsOf: directory.appendingPathComponent("installed-model"), encoding: .utf8) else { return false }
        let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        return (url == directory || url.path.hasPrefix(directory.path + "/"))
            && FileManager.default.fileExists(atPath: url.path)
    }

    static func removeInstalled(_ model: FluidModel) throws {
        let url = directory(for: model)
        guard installed(model),
              try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.removeItem(at: url)
    }
}

/// Ограниченный JSON-lines транспорт. Ни чтение pipe, ни ожидание Core ML
/// не блокируют главный поток. Сообщения библиотеки без префикса игнорируются.
final class ASRProcess {
    var onEvent: (([String: Any]) -> Void)?
    var onExit: (() -> Void)?
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "TableScribe.asr.write", qos: .userInitiated)
    private let executable: URL?
    private let directory: URL
    private var pendingBytes = 0 // Только main.
    private var stopped = false

    init(executable: URL? = FluidModelStore.executable, directory: URL = FluidModelStore.directory(for: .nemotron)) {
        self.executable = executable
        self.directory = directory
    }

    func start(mode: String, model: FluidModel = .nemotron) throws {
        guard let executable else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        signal(SIGPIPE, SIG_IGN)
        process.executableURL = executable
        process.arguments = [mode, directory.path, model.rawValue]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let handle = output.fileHandleForReading
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer = Data()
            while true {
                let data = handle.availableData
                if data.isEmpty { break }
                buffer.append(data)
                // Ограничение на случай повреждённого/неожиданного stdout.
                if buffer.count > 2_000_000 { buffer.removeAll() }
                while let newline = buffer.firstIndex(of: 10) {
                    let line = buffer.subdata(in: 0..<newline)
                    buffer.removeSubrange(0...newline)
                    let prefix = Data("TABLE_SCRIBE_ASR ".utf8)
                    guard line.starts(with: prefix),
                          let event = try? JSONSerialization.jsonObject(with: line.dropFirst(prefix.count)) as? [String: Any] else { continue }
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !self.stopped else { return }
                        self.onEvent?(event)
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.onExit?()
            }
        }
    }

    @discardableResult
    func send(_ object: [String: Any]) -> Bool {
        guard !stopped, process.isRunning,
              var data = try? JSONSerialization.data(withJSONObject: object, options: .withoutEscapingSlashes) else { return false }
        data.append(10)
        guard pendingBytes + data.count <= 8_000_000 else { return false }
        pendingBytes += data.count
        let count = data.count
        writer.async { [weak self, input] in
            do { try input.fileHandleForWriting.write(contentsOf: data) }
            catch { DispatchQueue.main.async { [weak self] in self?.onExit?() } }
            DispatchQueue.main.async { [weak self] in self?.pendingBytes -= count }
        }
        return true
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        onEvent = nil; onExit = nil
        if process.isRunning { process.terminate() }
        // После SIGTERM чтение/запись завершаются, не ждём их на main.
        writer.async { [input] in try? input.fileHandleForWriting.close() }
    }
    deinit { if process.isRunning { process.terminate() } }
}

final class FluidSpeechClient {
    private var worker: ASRProcess?
    private var id = UUID().uuidString
    private var finishing: ((String?) -> Void)?
    private var finishTimeout: DispatchWorkItem?
    private(set) var healthy = false
    private var model: FluidModel = .nemotron
    private let makeWorker: (FluidModel) -> ASRProcess
    private let isInstalled: (FluidModel) -> Bool
    private let finishDeadline: TimeInterval?

    init(makeWorker: @escaping (FluidModel) -> ASRProcess = { ASRProcess(directory: FluidModelStore.directory(for: $0)) },
         isInstalled: @escaping (FluidModel) -> Bool = { FluidModelStore.supported && FluidModelStore.installed($0) },
         finishDeadline: TimeInterval? = nil) {
        self.makeWorker = makeWorker
        self.isInstalled = isInstalled
        self.finishDeadline = finishDeadline
    }

    func warmUp(model: FluidModel = .nemotron) {
        if self.model != model { unload(); self.model = model }
        guard isInstalled(model), worker == nil else { return }
        let worker = makeWorker(model)
        worker.onEvent = { [weak self] event in self?.receive(event) }
        worker.onExit = { [weak self] in self?.fail() }
        self.worker = worker
        do { try worker.start(mode: "serve", model: model); healthy = true }
        catch { fail() }
    }

    func start(model: FluidModel = .nemotron, language: String, vocabulary: [String] = []) {
        cancel()
        warmUp(model: model)
        id = UUID().uuidString
        let terms = model.supportsVocabulary ? SpeechVocabulary.normalize(vocabulary) : []
        guard worker?.send(["action": "start", "id": id, "language": language, "vocabulary": terms]) == true else { fail(); return }
    }

    func finish(audio: URL, completion: @escaping (String?) -> Void) {
        guard healthy else { completion(nil); return }
        finishing = completion
        guard worker?.send(["action": "transcribe", "id": id, "path": audio.path]) == true else {
            fail()
            return
        }
        // Сбой Core ML не должен бесконечно задерживать финальное распознавание.
        let timeout = DispatchWorkItem { [weak self] in self?.fail() }
        finishTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + (finishDeadline ?? model.finishDeadline), execute: timeout)
    }

    func cancel() {
        finishTimeout?.cancel(); finishTimeout = nil
        finishing = nil
        _ = worker?.send(["action": "cancel", "id": id])
        id = UUID().uuidString
    }

    func unload() { cancel(); worker?.stop(); worker = nil; healthy = false }

    private func receive(_ event: [String: Any]) {
        let kind = event["event"] as? String
        if kind == "error", event["id"] == nil || event["id"] as? String == id { fail(); return }
        guard event["id"] as? String == id else { return }
        if kind == "final" {
            finishTimeout?.cancel(); finishTimeout = nil
            let callback = finishing; finishing = nil
            let text = (event["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            callback?(text)
        }
    }

    private func fail() {
        healthy = false
        worker?.stop(); worker = nil
        finishTimeout?.cancel(); finishTimeout = nil
        let callback = finishing; finishing = nil
        callback?(nil)
    }
}
