import Foundation

private final class ControlledWhisper: LiveWhisperEngine {
    var requests: [UInt8] = []
    var lengths: [Int] = []
    private var pending: ((Result<WhisperTranscript, Error>) -> Void)?

    func prepare(_ completion: @escaping (Bool) -> Void) { completion(true) }

    func recognize(_ pcm: Data, language: String, prompt: String,
                   completion: @escaping (Result<WhisperTranscript, Error>) -> Void) {
        precondition(pending == nil, "Discord должен распознавать фрагменты по одному")
        lengths.append(pcm.count)
        requests.append(pcm.first!)
        pending = completion
    }

    func resolve(_ result: Result<String, Error>) {
        let callback = pending!
        pending = nil
        callback(result.map { WhisperTranscript(text: $0) })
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
    try testStreamingRecognition(settings: settings)

    func send(_ live: LiveRecognition, id: Int, track: String, start: Int) {
        live.accept(id: id, track: track, number: track == "A" ? 1 : 2, elapsed: start, end: start + 500,
                    voicedStart: start + 100, voicedEnd: start + 400,
                    encodedAudio: Data(repeating: UInt8(id), count: 16_000).base64EncodedString(), turnID: id, final: true)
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
    live.onTurns = { finished = $0.map(\.id) }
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

private func testStreamingRecognition(settings: Settings) throws {
    func push(_ live: LiveRecognition, _ event: Int, _ start: Int, final: Bool = false,
              duration: Int = 5000, turn: Int = 1, track: String = "A", onset: Int = 0, forced: Bool = false) {
        live.accept(id: event, track: track, number: track == "A" ? 1 : 2,
                    elapsed: start, end: start + duration, voicedStart: onset, voicedEnd: start + duration,
                    encodedAudio: Data(repeating: UInt8(event), count: duration * 32).base64EncodedString(),
                    turnID: turn, final: final, breakBefore: forced)
    }

    let engine = ControlledWhisper()
    let live = LiveRecognition(settings: settings) { _ in engine }
    var feed: [LiveRecognition.Turn] = []
    live.onTurns = { feed = $0 }
    let script = "one two three four five six seven eight nine ten один два три четыре пять six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen twenty".components(separatedBy: " ")
    for index in 1...6 {
        push(live, index, (index - 1) * 5000)
        let first = index <= 5 ? 0 : 15
        var words = Array(script[first..<(index * 5)])
        if index == 1 { words[4] = "fiv" }
        engine.resolve(.success(words.joined(separator: " ")))
        precondition(feed.count == 1 && feed[0].id == 1 && feed[0].start == 0)
        if index == 1 { precondition(feed[0].stable.isEmpty && feed[0].draft.hasSuffix("fiv")) }
        if index == 2 { precondition(feed[0].stable == "one two three four" && feed[0].draft.hasPrefix("five ")) }
    }
    push(live, 7, 30000, final: true, duration: 60)
    var outcome: LiveRecognition.Outcome?
    live.finish(aliases: [:], players: [:]) { outcome = $0 }
    precondition(outcome == nil)
    engine.resolve(.success(script.suffix(15).joined(separator: " ") + " done"))
    precondition(engine.lengths == [5, 10, 15, 20, 25, 15].map { $0 * 32000 } + [15060 * 32])
    precondition(feed.count == 1 && feed[0].draft.isEmpty && feed[0].end == 30.06)
    precondition(outcome?.incomplete == false && outcome?.turns.count == 1)
    precondition(outcome?.turns.first?.text == script.joined(separator: " ") + " done")
    precondition(outcome?.turns.first?.text == feed[0].text)

    // Busy engine: keep mandatory checkpoints and finals, replace stale previews.
    let slow = ControlledWhisper()
    let backlog = LiveRecognition(settings: settings) { _ in slow }
    backlog.onTurns = { feed = $0 }
    for i in 1...7 { push(backlog, i, (i - 1) * 5000) }
    push(backlog, 8, 2200, final: true, duration: 400, turn: 8, track: "B", onset: 2200)
    slow.resolve(.failure(URLError(.timedOut)))
    slow.resolve(.success(script.prefix(25).joined(separator: " ")))
    precondition(slow.requests == [1, 1, 8])
    slow.resolve(.success("Yes!"))
    precondition(slow.lengths == [160000, 800000, 12800, 640000])
    push(backlog, 9, 35000, final: true, duration: 0)
    let remaining = script.suffix(15).joined(separator: " ") + " a b c d e"
    slow.resolve(.success(remaining))
    precondition(slow.requests.count == 4 && feed[0].draft.isEmpty)
    outcome = nil
    backlog.finish(aliases: [:], players: [:]) { outcome = $0 }
    precondition(outcome?.incomplete == false && feed.map(\.id) == [1, 8])
    precondition(outcome?.turns.map(\.text) == [script.joined(separator: " ") + " a b c d e", "Yes!"])

    // The two screenshot examples, with real gaps. A late interruption must
    // also be able to split a pair previously displayed as one.
    let short = ControlledWhisper()
    let reactions = LiveRecognition(settings: settings) { _ in short }
    reactions.onTurns = { feed = $0 }
    func say(_ id: Int, _ start: Int, _ duration: Int, _ text: String, _ track: String = "A", forced: Bool = false) {
        push(reactions, id, start, final: true, duration: duration, turn: id, track: track, onset: start, forced: forced)
        short.resolve(.success(text))
    }
    say(1, 0, 320, "Ha!")
    say(2, 3946, 220, "Absolutely.")
    say(3, 31935, 340, "Mm-hm.")
    say(4, 37494, 480, "Uh-huh.")
    say(5, 39333, 1000, "Mm-hmm.")
    precondition(feed.count == 5)
    say(6, 40833, 500, "OK.")
    precondition(feed.count == 5 && feed.last?.text == "Mm-hmm. OK.")
    say(7, 40500, 200, "Wait!", "B")
    say(8, 41500, 300, "After pause.", forced: true)
    precondition(feed.map(\.id) == [1, 2, 3, 4, 5, 7, 6, 8])
    outcome = nil
    reactions.finish(aliases: [:], players: [:]) { outcome = $0 }
    precondition(outcome?.turns.map(\.text) == feed.map(\.text))

    let raw = #"{"text":" Yes yes now","words":[{"word":" Yes","start":0,"end":0.4},{"word":" yes","start":1,"end":1.4},{"word":" now","start":9,"end":10}]}"#
    let timed = try JSONDecoder().decode(WhisperTranscript.self, from: Data(raw.utf8))
    var transcript = StreamingTranscript()
    transcript.update(timed, from: 0, to: 10, checkpoint: false, final: false)
    transcript.update(timed, from: 0, to: 10, checkpoint: false, final: false)
    precondition(transcript.stableText == "Yes yes" && transcript.previewText == "now")
    print("OK: потоковая речь — 5–25 с, перекрытие, уточнение, приоритет, паузы и поздняя перебивка")
}
