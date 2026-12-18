import Foundation

/// Распознаёт сохранённую WAV-запись при повторном анализе сессии.
enum WhisperFileTranscriber {
    enum Failure: Error {
        case missingScript
        case missingModel
        case emptyTranscription
        case transcription(String)
    }

    static func transcribe(file: URL, outputDirectory: URL,
                    completion: @escaping (Result<String, Error>) -> Void) -> Process? {
        guard let script = Paths.transcribeScript else {
            completion(.failure(Failure.missingScript))
            return nil
        }
        let settings = SettingsStore.load()
        guard let model = WhisperModelStore.activeModel(settings: settings) else {
            completion(.failure(Failure.missingModel))
            return nil
        }

        let result = outputDirectory.appendingPathComponent("result.txt")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path, file.path, result.path]
        process.environment = makeEnvironment(model: model, settings: settings)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { proc in
            let text = (try? String(contentsOf: result, encoding: .utf8)) ?? ""
            let failureFile = URL(fileURLWithPath: result.path + ".err")
            let failure = (try? String(contentsOf: failureFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                if proc.terminationStatus == 0 {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        completion(.failure(Failure.emptyTranscription))
                    } else {
                        completion(.success(text))
                    }
                } else if proc.terminationStatus == 130 || proc.terminationStatus == 143 {
                    // Процесс остановлен пользователем — окно уже показало «Отменено».
                    return
                } else {
                    completion(.failure(Failure.transcription(
                        failure?.isEmpty == false ? failure! : "Не удалось расшифровать аудио.")))
                }
            }
        }
        do {
            try process.run()
            Log.write("import: запущена расшифровка \(file.lastPathComponent)")
        } catch {
            completion(.failure(error))
            return nil
        }
        return process
    }

    private static func makeEnvironment(model: WhisperModelFile, settings: Settings) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["DICTATE_STATE_DIR"] = Paths.state.path
        environment["WHISPER_MODEL"] = model.path

        if let server = WhisperModelStore.bundledServer {
            environment["WHISPER_SERVER_BIN"] = server.path
        }
        if let cli = WhisperModelStore.bundledCLI {
            environment["WHISPER_CLI_BIN"] = cli.path
        }
        if let vad = WhisperModelStore.bundledVAD {
            environment["WHISPER_VAD_MODEL"] = vad.path
        }
        let vocabulary = SpeechVocabulary.prompt(settings.recognitionVocabulary)
        let forwarded: [(String, String?)] = [
            ("WHISPER_LANG", settings.language.isEmpty ? nil : settings.language),
            ("WHISPER_PROMPT", vocabulary),
        ]
        for (key, value) in forwarded {
            environment[key] = value
        }

        environment["PATH"] = Paths.commandSearchPath
        return environment
    }
}

extension WhisperFileTranscriber.Failure: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .missingScript:
            return "В ресурсах приложения не найден transcribe-file.sh"
        case .missingModel:
            return "Модель Whisper не выбрана — откройте Настройки → Распознавание"
        case .emptyTranscription:
            return "Речь не распознана — возможно, в файле тишина или музыка."
        case .transcription(let message):
            return message
        }
    }
}
