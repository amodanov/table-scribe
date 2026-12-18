import Combine
import Darwin
import Foundation

@MainActor
final class DiscordRecording: ObservableObject {
    enum State {
        case idle, connecting, recording(String), reconnecting(String), stopping, processing(String), ready(URL, String)
        case failed(String, directory: URL?)
    }

    struct Participant: Identifiable {
        let id: String
        var name: String
        var present: Bool
        var muted: Bool
        var included = true
        var lastAudio: TimeInterval?
        var spectrum: [CGFloat] = []
    }

    static let keychainAccount = "discord-bot-token"
    @Published private(set) var state: State = .idle
    @Published private(set) var participants: [String: Participant] = [:]
    @Published private(set) var gmID: String?
    @Published private(set) var characters: [GameCharacter] = []
    @Published private(set) var turns: [LiveRecognition.Turn] = []
    @Published private(set) var liveMessage: String?
    @Published private(set) var paused = false
    @Published private(set) var pausePending = false
    @Published var assignmentError: String?
    private(set) var companyName = ""
    private(set) var channelName = ""
    private(set) var language = ""
    private(set) var companyID: UUID?
    private var pendingChannelID: String?
    private var settings: Settings?
    private var live: LiveRecognition?
    private var startedAt: TimeInterval?
    private var pauseStarted: TimeInterval?
    private var pausedFor: TimeInterval = 0
    private var stoppedAt: TimeInterval?
    private var analyzers: [String: AudioSpectrumAnalyzer] = [:]
    private var worker: Process?
    private var input: FileHandle?
    private var error: String?
    private var receivedUtterances = 0
    private var speechComplete = false
    private let results = RecordingResults.shared

    var isCapturing: Bool { worker != nil }

    var showsSession: Bool {
        if case .idle = state { return false }
        return true
    }

    func returnToLauncher() {
        guard worker == nil, !results.usesModels else { return }
        state = .idle
    }

    func elapsed(at now: TimeInterval) -> TimeInterval {
        guard let startedAt else { return 0 }
        return max(0, (stoppedAt ?? pauseStarted ?? now) - startedAt - pausedFor)
    }

    func isSpeaking(_ participant: Participant, at now: TimeInterval) -> Bool {
        guard case .recording = state, !paused, participant.included, participant.present, !participant.muted,
              let lastAudio = participant.lastAudio else { return false }
        return now - lastAudio < 0.8
    }

    func setGM(_ id: String?) { gmID = id }

    func refreshCharacters() { characters = CharacterStore.shared.characters }

    func characterID(_ id: String) -> UUID? {
        guard let companyID, let name = participants[id]?.name else { return nil }
        return CharacterStore.shared.discordCharacter(company: companyID, participant: id, nickname: name)
    }

    func assignCharacter(_ character: UUID?, to id: String) {
        guard let companyID else { return }
        do {
            try CharacterStore.shared.assignDiscordCharacter(character, company: companyID, participant: id)
            refreshCharacters()
        } catch { assignmentError = error.localizedDescription }
    }

    func createCharacter(_ name: String, for id: String) {
        do {
            try CharacterStore.shared.saveCharacter(id: nil, name: name)
            refreshCharacters()
            if let character = characters.first(where: { $0.name == CharacterStore.trim(name) }) {
                assignCharacter(character.id, to: id)
            }
        } catch { assignmentError = error.localizedDescription }
    }

    func speakerName(_ id: String) -> String? {
        if id == gmID { return "Гейммастер" }
        if let character = characters.first(where: { $0.id == characterID(id) }) { return character.name }
        return participants[id]?.name
    }

    func include(_ id: String, _ included: Bool) {
        guard participants[id] != nil, write(Command(kind: "include", id: id, included: included)) else { return }
        participants[id]?.included = included
        participants[id]?.lastAudio = nil
        participants[id]?.spectrum = []
    }

    func togglePause() {
        guard !pausePending, write(Command(kind: "pause", paused: !paused)) else { return }
        pausePending = true
    }

    private func write(_ command: Command) -> Bool {
        guard let input else { return false }
        do {
            try input.write(contentsOf: JSONEncoder().encode(command) + Data([10]))
            return true
        } catch {
            self.error = "Не удалось передать команду записи процессу Discord."
            stop()
            return false
        }
    }

    func start(token: String, channelID: String, company: Campaign) throws {
        guard worker == nil, !results.usesModels else { throw Failure.busy }
        guard let node = Self.node else { throw Failure.nodeMissing }
        guard let script = Bundle.main.resourceURL?.appendingPathComponent("discord/record.mjs"),
              FileManager.default.fileExists(atPath: script.path) else { throw Failure.helperMissing }
        let root = Paths.sessionRecordings
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let directory = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let configuration = Configuration(token: token, channelID: channelID, partyName: company.name, campaignID: company.id,
                                          minimumDbfs: DiscordSpeechLevel.minimumDbfs)
        let request = try JSONEncoder().encode(configuration) + Data([10])
        let process = Process()
        let toWorker = Pipe()
        let fromWorker = Pipe()
        process.executableURL = node
        process.arguments = [script.path, directory.path]
        process.environment = ProcessInfo.processInfo.environment.filter { !["NODE_OPTIONS", "NODE_PATH"].contains($0.key) }
        process.standardInput = toWorker
        process.standardOutput = fromWorker
        process.standardError = FileHandle.nullDevice
        try process.run()
        worker = process
        let commandPipe = toWorker.fileHandleForWriting
        _ = fcntl(commandPipe.fileDescriptor, F_SETNOSIGPIPE, 1)
        input = commandPipe
        error = nil
        receivedUtterances = 0
        speechComplete = false
        companyID = company.id
        pendingChannelID = channelID
        companyName = company.name
        channelName = ""
        participants = [:]
        analyzers = [:]
        gmID = nil
        paused = false
        pausePending = false
        startedAt = nil
        pauseStarted = nil
        stoppedAt = nil
        pausedFor = 0
        turns = []
        assignmentError = nil
        refreshCharacters()
        let settings = SettingsStore.load()
        self.settings = settings
        let live = LiveRecognition(settings: settings)
        self.live = live
        liveMessage = nil
        live.onFinalTurn = { [weak self] turn in
            guard let self, turn.text.unicodeScalars.contains(where: CharacterSet.alphanumerics.contains) else { return }
            // Overlapping speakers can finish out of order. Keep only the visible window sorted.
            var recent = self.turns
            let index = recent.firstIndex { ($0.start, $0.id) > (turn.start, turn.id) } ?? recent.endIndex
            recent.insert(turn, at: index)
            if recent.count > 160 { recent.removeFirst() }
            self.turns = recent
        }
        live.onChange = { [weak self, weak live] in
            guard let self, let live else { return }
            let message = live.incomplete ? "После сессии восстановим расшифровку по аудиодорожкам" : live.profileMessage
            if self.liveMessage != message { self.liveMessage = message }
        }
        live.prepare()
        language = settings.language
        state = .connecting

        let output = fromWorker.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var buffer = Data()
            while true {
                let bytes = output.availableData
                if bytes.isEmpty { break }
                buffer.append(bytes)
                while let newline = buffer.firstIndex(of: 10) {
                    if let event = try? JSONDecoder().decode(Event.self, from: Data(buffer[..<newline])) {
                        DispatchQueue.main.async { [weak self] in self?.receive(event) }
                    }
                    buffer.removeSubrange(...newline)
                }
                if buffer.count > 720_000 { buffer.removeAll() }
            }
            process.waitUntilExit()
            DispatchQueue.main.async { [weak self] in self?.finished(in: directory, exitStatus: process.terminationStatus) }
        }

        do { try input?.write(contentsOf: request) }
        catch {
            self.error = "Не удалось передать настройки записи процессу Discord."
            stop()
        }
    }

    func stop() {
        guard let input else { return }
        stoppedAt = ProcessInfo.processInfo.systemUptime
        state = .stopping
        try? input.close()
        self.input = nil
    }

    private func receive(_ event: Event) {
        switch event.kind {
        case "recording":
            switch state {
            case .connecting, .reconnecting:
                if startedAt == nil {
                    startedAt = ProcessInfo.processInfo.systemUptime
                    if let companyID, let pendingChannelID {
                        do { try CampaignCatalog.rememberDiscordChannel(pendingChannelID, for: companyID) }
                        catch { Log.write("discord: не удалось сохранить выбор канала") }
                        self.pendingChannelID = nil
                    }
                }
                channelName = event.message
                state = .recording(event.message)
            default: break
            }
        case "reconnecting":
            if case .recording = state { state = .reconnecting(event.message) }
        case "participant":
            guard let id = event.id, let name = event.name else { return }
            var participant = participants[id] ?? Participant(id: id, name: name, present: true, muted: false)
            participant.name = name
            participant.present = event.present ?? false
            participant.muted = event.muted ?? false
            if !participant.present || participant.muted {
                participant.lastAudio = nil
                participant.spectrum = []
                if !participant.present { analyzers.removeValue(forKey: id) }
            }
            participants[id] = participant
        case "audio":
            if let id = event.id, let data = event.data { receiveMeter(id: id, data: data) }
        case "pause":
            guard let value = event.paused else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if value && !paused { pauseStarted = now }
            if !value, let pauseStarted {
                pausedFor += now - pauseStarted
                self.pauseStarted = nil
            }
            paused = value
            pausePending = false
        case "speech":
            guard let live, let id = event.utterance, let track = event.track,
                  let number = event.number, let elapsed = event.elapsed, let end = event.end, let data = event.data,
                  let voicedStart = event.voicedStart, let voicedEnd = event.voicedEnd else { return }
            if id != receivedUtterances + 1 { live.incomplete = true }
            live.accept(id: id, track: track, number: number, elapsed: elapsed, end: end,
                        voicedStart: voicedStart, voicedEnd: voicedEnd, encodedAudio: data)
            receivedUtterances += 1
        case "speechComplete":
            speechComplete = event.utterance == receivedUtterances
        case "warning": Log.write("discord: \(event.message)")
        case "error":
            error = event.message
            Log.write("discord: \(event.message)")
        default: break
        }
    }

    private func receiveMeter(id: String, data: String) {
        guard case .recording = state, !paused, var participant = participants[id],
              participant.present, !participant.muted, participant.included,
              data.utf8.count <= 2_732, let pcm = Data(base64Encoded: data),
              pcm.count == AudioSpectrumAnalyzer.frameSize * 2 else { return }
        let audible = pcm.withUnsafeBytes { bytes in
            DiscordSpeechLevel.power(in: bytes, samples: 0..<AudioSpectrumAnalyzer.frameSize)
                >= DiscordSpeechLevel.samplePower(at: DiscordSpeechLevel.minimumDbfs)
        }
        if audible {
            let analyzer = analyzers[id] ?? AudioSpectrumAnalyzer()
            analyzers[id] = analyzer
            participant.lastAudio = ProcessInfo.processInfo.systemUptime
            participant.spectrum = analyzer.consume(pcm) ?? []
        } else if participant.spectrum.isEmpty { return }
        else { participant.spectrum = [] }
        participants[id] = participant
    }

    private func finished(in directory: URL, exitStatus: Int32) {
        let stopping: Bool
        if case .stopping = state { stopping = true } else { stopping = false }
        try? input?.close()
        input = nil
        worker = nil
        stoppedAt = stoppedAt ?? ProcessInfo.processInfo.systemUptime
        let capturedSpeech = live
        live = nil
        guard FileManager.default.fileExists(atPath: TrackRecording.manifestURL(in: directory).path) else {
            if let error { state = .failed(error, directory: nil) }
            else if stopping && exitStatus == 0 { state = .idle }
            else { state = .failed("Помощник Discord завершился до сохранения записи. Проверьте Node.js и зависимости.", directory: nil) }
            return
        }
        let manifest: TrackRecording.Manifest
        do {
            var saved = try TrackRecording.Manifest.load(from: directory)
            for index in saved.tracks.indices {
                let id = saved.tracks[index].trackIdentifier
                if let name = speakerName(id), let player = participants[id]?.name {
                    saved.tracks[index].sourceName = name
                    saved.tracks[index].playerName = name == player ? nil : player
                }
            }
            try saved.save(in: directory)
            manifest = saved
        } catch {
            state = .failed("Не удалось сохранить имена дорожек: \(error.localizedDescription)", directory: directory)
            return
        }
        let interruption = manifest.interruptionReason ?? error
        results.onChange = { [weak self] in self?.updateResult(in: directory, interruption: interruption) }
        results.recordingSaved(in: directory, manifest: manifest, live: speechComplete ? capturedSpeech : nil,
                               settings: settings ?? SettingsStore.load())
    }

    private func updateResult(in directory: URL, interruption: String?) {
        switch results.state {
        case .processing(let message): state = .processing(status(message, interruption: interruption))
        case .ready(let message): state = .ready(TrackTranscriber.resultURL(in: directory), status(message, interruption: interruption))
        case .failed(let message): state = .failed(status(message, interruption: interruption), directory: directory)
        case .empty: break
        }
    }

    private func status(_ message: String, interruption: String?) -> String {
        [interruption, message].compactMap { $0 }.joined(separator: " ")
    }

    private static var node: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let nvm = home.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        let versions = (try? FileManager.default.contentsOfDirectory(at: nvm, includingPropertiesForKeys: nil)) ?? []
        let nvmBins = versions.sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
            .map { $0.appendingPathComponent("bin/node") }
        let pathBins = Paths.commandSearchPath.split(separator: ":").map {
            URL(fileURLWithPath: String($0)).appendingPathComponent("node")
        }
        return (pathBins + nvmBins).first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private struct Configuration: Encodable {
        let token: String
        let channelID: String
        let partyName: String
        let campaignID: UUID
        let minimumDbfs: Double
    }

    private struct Command: Encodable {
        let kind: String
        var id: String?
        var included: Bool?
        var paused: Bool?
    }

    private struct Event: Decodable {
        let kind: String
        let message: String
        let id: String?
        let name: String?
        let present: Bool?
        let muted: Bool?
        let paused: Bool?
        let utterance: Int?
        let track: String?
        let number: Int?
        let elapsed: Int?
        let end: Int?
        let voicedStart: Int?
        let voicedEnd: Int?
        let data: String?
    }

    private enum Failure: LocalizedError {
        case nodeMissing, helperMissing, busy

        var errorDescription: String? {
            switch self {
            case .busy: return "Дождитесь завершения текущей расшифровки."
            case .nodeMissing: return "Для записи Discord нужен Node.js 22.12 или новее."
            case .helperMissing: return "В сборке отсутствует помощник записи Discord."
            }
        }
    }
}
