import Foundation

/// Одноразовый вызов выбранного AI-провайдера.
enum AIClient {
    enum AIError: LocalizedError {
        case invalidBaseURL(String)
        case badResponse(String)
        case emptyAnswer
        case contextLimit

        var errorDescription: String? {
            switch self {
            case .invalidBaseURL(let text): return text
            case .badResponse(let text): return "Некорректный ответ: \(text)"
            case .emptyAnswer: return "Модель вернула пустой ответ"
            case .contextLimit: return "Запрос превышает контекст модели."
            }
        }
    }

    static func isContextLimit(_ error: Error) -> Bool {
        if case .contextLimit = error as? AIError { return true }
        return isContextErrorResponse(error.localizedDescription)
    }

    static func isContextErrorResponse(_ message: String) -> Bool {
        let text = message.lowercased()
        return ["context_length_exceeded", "context_window_exceeded", "context length",
                "context window", "prompt is too long", "input is too long", "context overflow"]
            .contains { text.contains($0) }
    }

    static func shouldRetryArchiveRequest(_ error: Error) -> Bool {
        guard let error = error as? URLError else { return false }
        return [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(error.code)
    }

    static func logArchiveUsage(_ usage: Any?) {
        guard let usage = usage as? [String: Any],
              let input = (usage["input_tokens"] ?? usage["prompt_tokens"] ?? usage["input"]) as? Int,
              let output = (usage["output_tokens"] ?? usage["completion_tokens"] ?? usage["output"]) as? Int else { return }
        Log.write("archive AI usage: inputTokens=\(input) outputTokens=\(output)")
    }

    static func generate(provider: AIProvider, system: String, text: String, apiKey: String? = nil,
                         recordUsage: Bool = false,
                         completion: @escaping (Result<String, Error>) -> Void) {
        switch provider.kind {
        case .openai, .anthropic:
            let base: String
            do {
                base = try AIProviderURL.validateBase(provider.baseURL)
            } catch {
                finish(.failure(AIError.invalidBaseURL(error.localizedDescription)), completion)
                return
            }
            if provider.kind == .openai {
                openAIRequest(provider: provider, system: system, text: text,
                              baseURL: base, apiKey: apiKey, recordUsage: recordUsage, completion: completion)
            } else {
                anthropicRequest(provider: provider, system: system, text: text,
                                 baseURL: base, apiKey: apiKey, recordUsage: recordUsage, completion: completion)
            }
        case .opencode, .chatgpt:
            Task {
                do {
                    let answer: String
                    if provider.kind == .chatgpt {
                        answer = try await ChatGPTProvider.shared.generate(accountID: provider.providerID,
                            model: provider.model, system: system, text: text, recordUsage: recordUsage)
                    } else {
                        answer = try await OpenCodeProvider.generate(provider: provider, system: system, text: text, recordUsage: recordUsage)
                    }
                    finish(.success(answer), completion)
                } catch {
                    finish(.failure(error), completion)
                }
            }
        }
    }

    /// Stateless text generation for the chronicle. Cancellation propagates to the
    /// HTTP request, and only the explicitly supplied campaign payload is sent.
    static func generateChronicle(provider: AIProvider, text: String) async throws -> String {
        try Task.checkCancellation()
        let system = CampaignChronicle.prompt
        switch provider.kind {
        case .chatgpt:
            return try await ChatGPTProvider.shared.generate(accountID: provider.providerID,
                model: provider.model, system: system, text: text)
        case .opencode:
            return try await OpenCodeProvider.generate(provider: provider, system: system, text: text)
        case .openai, .anthropic:
            var base = try AIProviderURL.validateBase(provider.baseURL)
            while base.hasSuffix("/") { base.removeLast() }
            let anthropic = provider.kind == .anthropic
            let payload: [String: Any]
            if anthropic {
                if !base.hasSuffix("/messages") {
                    base += base.hasSuffix("/v1") ? "/messages" : "/v1/messages"
                }
                payload = ["model": provider.model, "system": system, "temperature": 0,
                           "max_tokens": 4096, "messages": [["role": "user", "content": text]]]
            } else {
                if !base.hasSuffix("/chat/completions") { base += "/chat/completions" }
                payload = ["model": provider.model, "temperature": 0,
                           "messages": [["role": "system", "content": system], ["role": "user", "content": text]]]
            }
            guard let url = URL(string: base) else { throw AIError.invalidBaseURL("Некорректный адрес AI.") }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if anthropic { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
            if let key = requestKey(nil, provider: provider) {
                request.setValue(anthropic ? key : "Bearer " + key, forHTTPHeaderField: anthropic ? "x-api-key" : "Authorization")
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: payload)
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 413 || (!(200...299).contains(status) && isContextErrorResponse(String(decoding: data, as: UTF8.self))) {
                throw AIError.contextLimit
            }
            guard (200...299).contains(status),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw AIError.badResponse("HTTP \(status)")
            }
            let answer: String?
            if anthropic {
                guard json["stop_reason"] as? String != "max_tokens" else { throw AIError.contextLimit }
                answer = (json["content"] as? [[String: Any]])?.filter { $0["type"] as? String == "text" }
                    .compactMap { $0["text"] as? String }.joined()
            } else {
                let choice = (json["choices"] as? [[String: Any]])?.first
                guard choice?["finish_reason"] as? String != "length" else { throw AIError.contextLimit }
                answer = (choice?["message"] as? [String: Any])?["content"] as? String
            }
            guard let answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw AIError.emptyAnswer
            }
            return answer
        }
    }

    private static func openAIRequest(provider: AIProvider,
                                      system: String,
                                      text: String,
                                      baseURL: String,
                                      apiKey: String?,
                                      recordUsage: Bool,
                                      completion: @escaping (Result<String, Error>) -> Void) {
        let urlString: String
        if baseURL.hasSuffix("/chat/completions") {
            urlString = baseURL
        } else {
            urlString = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions"
        }
        guard let url = URL(string: urlString) else {
            finish(.failure(AIError.badResponse("некорректный URL \(urlString)")), completion)
            return
        }

        let payload: [String: Any] = [
            "model": provider.model.isEmpty ? "deepseek-flash" : provider.model,
            "temperature": 0,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": "<text>\(text)</text>"],
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
            finish(.failure(AIError.badResponse("не удалось собрать JSON")), completion)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = requestKey(apiKey, provider: provider)
        if let key {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = data

        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                finish(.failure(error), completion)
                return
            }
            if (response as? HTTPURLResponse)?.statusCode == 413 {
                finish(.failure(AIError.contextLimit), completion)
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let text = message["content"] as? String else {
                let raw = data.flatMap { String(data: $0, encoding: .utf8) } ?? "пусто"
                finish(.failure(isContextErrorResponse(raw) ? AIError.contextLimit : AIError.badResponse(String(raw.prefix(200)))), completion)
                return
            }
            if recordUsage {
                logArchiveUsage(json["usage"])
                if choices.first?["finish_reason"] as? String == "length" {
                    finish(.failure(AIError.badResponse("Модель вернула неполный ответ.")), completion)
                    return
                }
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                finish(.failure(AIError.emptyAnswer), completion)
                return
            }
            finish(.success(text), completion)
        }
        task.resume()
    }

    private static func anthropicRequest(provider: AIProvider,
                                         system: String,
                                         text: String,
                                         baseURL: String,
                                         apiKey: String?,
                                         recordUsage: Bool,
                                            completion: @escaping (Result<String, Error>) -> Void) {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let urlString: String
        if base.hasSuffix("/v1/messages") || base.hasSuffix("/messages") {
            urlString = base
        } else if base.hasSuffix("/v1") {
            urlString = base + "/messages"
        } else {
            urlString = base + "/v1/messages"
        }
        guard let url = URL(string: urlString) else {
            finish(.failure(AIError.badResponse("некорректный URL \(urlString)")), completion)
            return
        }

        let payload: [String: Any] = [
            "model": provider.model.isEmpty ? "claude-sonnet-4-20250514" : provider.model,
            "max_tokens": 4096,
            "temperature": 0,
            "system": system,
            "messages": [
                ["role": "user", "content": "<text>\(text)</text>"],
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
            finish(.failure(AIError.badResponse("не удалось собрать JSON")), completion)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let key = requestKey(apiKey, provider: provider)
        if let key {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        }
        request.httpBody = data

        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                finish(.failure(error), completion)
                return
            }
            if (response as? HTTPURLResponse)?.statusCode == 413 {
                finish(.failure(AIError.contextLimit), completion)
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let blocks = json["content"] as? [[String: Any]] else {
                let raw = data.flatMap { String(data: $0, encoding: .utf8) } ?? "пусто"
                finish(.failure(isContextErrorResponse(raw) ? AIError.contextLimit : AIError.badResponse(String(raw.prefix(200)))), completion)
                return
            }
            let text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
            if recordUsage { logArchiveUsage(json["usage"]) }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                finish(.failure(AIError.emptyAnswer), completion)
                return
            }
            finish(.success(text), completion)
        }
        task.resume()
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 90
        return URLSession(configuration: configuration,
                          delegate: RedirectGuard(),
                          delegateQueue: nil)
    }()

    private static func requestKey(_ explicit: String?, provider: AIProvider) -> String? {
        if let explicit { return sanitizedKey(explicit) }
        return sanitizedKey(Keychain.value(for: provider.keychainAccount))
            ?? sanitizedKey(ProcessInfo.processInfo.environment["OC_API_KEY"])
    }

    static func sanitizedKey(_ value: String?) -> String? {
        guard let value else { return nil }
        let key = value
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    private static func finish(_ result: Result<String, Error>,
                               _ completion: @escaping (Result<String, Error>) -> Void) {
        DispatchQueue.main.async { completion(result) }
    }
}

private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let original = task.originalRequest?.url,
              let target = request.url,
              original.scheme?.lowercased() == target.scheme?.lowercased(),
              original.host?.lowercased() == target.host?.lowercased(),
              original.port == target.port,
              (try? AIProviderURL.validateBase(target.absoluteString)) != nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
