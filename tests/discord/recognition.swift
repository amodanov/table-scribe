import Foundation

private final class ControlledWhisper: LiveWhisperEngine {
    var requests: [UInt8] = []
    private var pending: ((Result<String, Error>) -> Void)?

    func prepare(_ completion: @escaping (Bool) -> Void) { completion(true) }

    func recognize(_ pcm: Data, language: String, prompt: String,
                   completion: @escaping (Result<String, Error>) -> Void) {
        precondition(pending == nil, "Discord должен распознавать фрагменты по одному")
        requests.append(pcm.first!)
        pending = completion
    }

    func resolve(_ result: Result<String, Error>) {
        let callback = pending!
        pending = nil
        callback(result)
    }
}

func testDiscordRecognition(in root: URL) throws {
    let recordings = root.appendingPathComponent("recordings", isDirectory: true)
    let sessionID = UUID()
    let directory = recordings.appendingPathComponent(sessionID.uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var settings = Settings()
    let model = directory.appendingPathComponent("mock.bin")
    try (Data("lmgg".utf8) + Data(count: 1_000_000)).write(to: model)
    settings.whisperModelPath = model.path

    func send(_ live: LiveRecognition, id: Int, track: String, start: Int) {
        live.accept(id: id, track: track, number: track == "A" ? 1 : 2, elapsed: start, end: start + 500,
                    voicedStart: start + 100, voicedEnd: start + 400,
                    encodedAudio: Data(repeating: UInt8(id), count: 16_000).base64EncodedString())
    }

    // No WAV files. A complete stream must publish Markdown from the queue alone.
    let tracks = [
        TrackRecording.Track(number: 1, file: "A.wav", trackIdentifier: "A", startedAfterMilliseconds: 0,
                             sourceName: "Мираз", playerName: "Игрок"),
        TrackRecording.Track(number: 2, file: "B.wav", trackIdentifier: "B", startedAfterMilliseconds: 0,
                             sourceName: "Гейммастер")
    ]
    let manifest = TrackRecording.Manifest(id: sessionID, startedAt: Date(), endedAt: Date(),
                                                interrupted: false, tracks: tracks, pauses: [], source: "discord")
    try manifest.save(in: directory)

    let engine = ControlledWhisper()
    let live = LiveRecognition(settings: settings) { _ in engine }
    var finished: [Int] = []
    live.onFinalTurn = { finished.append($0.id) }
    live.prepare()
    send(live, id: 1, track: "A", start: 0)
    engine.resolve(.success("Смотрю."))
    send(live, id: 2, track: "B", start: 500)
    send(live, id: 3, track: "A", start: 1000)
    precondition(finished == [1] && engine.requests == [1, 2])

    let results = RecordingResults()
    results.recordingSaved(in: directory, manifest: manifest, live: live, settings: settings)
    precondition(results.usesModels && engine.requests == [1, 2])
    engine.resolve(.success("Подожди."))
    precondition(results.usesModels && engine.requests == [1, 2, 3])
    engine.resolve(.success("Иду."))
    precondition(finished == [1, 2, 3] && engine.requests == [1, 2, 3])
    guard case .ready = results.state else { preconditionFailure("Не удалось завершить очередь без WAV") }
    let note = try String(contentsOf: TrackTranscriber.resultURL(in: directory), encoding: .utf8)
    for word in ["Смотрю.", "Подожди.", "Иду.", "Мираз", "Гейммастер"] { precondition(note.contains(word)) }

    // Restart recovery skips older recording formats without attempting to open their audio files.
    let oldID = UUID()
    let oldRecordings = root.appendingPathComponent("old-recordings", isDirectory: true)
    let oldDirectory = oldRecordings.appendingPathComponent(oldID.uuidString)
    try FileManager.default.createDirectory(at: oldDirectory, withIntermediateDirectories: true)
    let oldManifest = TrackRecording.Manifest(id: oldID, startedAt: Date(), endedAt: Date(),
                                              interrupted: false, tracks: [], pauses: [])
    try oldManifest.save(in: oldDirectory)
    let recovered = RecordingResults()
    recovered.restoreLatest(in: oldRecordings)
    guard case .empty = recovered.state else {
        preconditionFailure("При запуске обрабатываются только записи Discord")
    }

    for overflow in [false, true] {
        let service = ControlledWhisper()
        let queue = LiveRecognition(settings: settings, maximumQueuedFinals: 1) { _ in service }
        send(queue, id: 1, track: "A", start: 0)
        send(queue, id: 2, track: "A", start: 500)
        if overflow { send(queue, id: 3, track: "A", start: 1000) }
        var output: LiveRecognition.Outcome?
        queue.finish(aliases: [:], players: [:]) { output = $0 }
        service.resolve(.success("Начало."))
        precondition(output == nil)
        service.resolve(overflow ? .success("Продолжение.") : .failure(URLError(.timedOut)))
        precondition(output?.incomplete == true && service.requests == [1, 2])
    }
    print("OK: Discord — завершение очереди без повтора, Markdown без WAV, ошибка Whisper и переполнение")
}
