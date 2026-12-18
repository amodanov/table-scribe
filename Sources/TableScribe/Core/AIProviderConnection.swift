import Combine
import Foundation

/// Один результат на сохранённый профиль. Черновики из редактора здесь не используются.
@MainActor
final class AIProviderConnection: ObservableObject {
    enum Status: Equatable {
        case idle, checking, available, failed(String)

        var failed: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    @Published private(set) var status: Status = .idle
    private(set) var provider: AIProvider?
    private(set) var revision = 0
    private var task: Task<Void, Never>?
    private let verify: (AIProvider) async throws -> Void

    init(verify: @escaping (AIProvider) async throws -> Void = AIProviderProbe.verify) {
        self.verify = verify
    }

    @discardableResult
    func check(_ profile: AIProvider?, force: Bool = false) -> Task<Void, Never>? {
        if profile == provider && !force { return task }
        task?.cancel()
        task = nil
        revision += 1
        provider = profile
        guard let profile else {
            status = .idle
            return nil
        }
        status = .checking
        task = Task { [weak self, verify] in
            let result: Status
            do {
                try await verify(profile)
                result = .available
            } catch {
                result = .failed(error.localizedDescription)
            }
            guard !Task.isCancelled else { return }
            self?.status = result
        }
        return task
    }

    func retry() {
        guard status != .checking else { return }
        check(provider, force: true)
    }
}

enum StartupSettingsTarget: Equatable {
    case discord, providers

    @MainActor
    static func check(discord: DiscordBotConnection, ai: AIProviderConnection, profile: AIProvider?,
                      waitForNotice: @MainActor () async -> Void) async -> Self? {
        let aiCheck = ai.check(profile)
        let revision = ai.revision
        await discord.check()
        if case .missingToken = discord.status { return .discord }
        // Ошибка бота остаётся в общей плашке до ответа AI.
        await aiCheck?.value
        guard discord.status.needsSettings || revision == ai.revision,
              let target = resolve(discord: discord.status, ai: ai.status) else { return nil }
        await waitForNotice()
        // Пока показывали ошибку, пользователь мог повторить проверку или сменить профиль.
        guard resolve(discord: discord.status, ai: ai.status) == target,
              target == .discord || revision == ai.revision else { return nil }
        return target
    }

    static func resolve(discord: DiscordBotConnection.Status, ai: AIProviderConnection.Status) -> Self? {
        if discord.needsSettings { return .discord }
        if discord.isConnected && ai.failed { return .providers }
        return nil
    }
}

/// Проверяем каталог, не отправляя провайдеру промпт или данные сессии.
enum AIProviderProbe {
    enum Failure: LocalizedError, Equatable {
        case model, credentials, catalog, http(Int)

        var errorDescription: String? {
            switch self {
            case .model: return "Выбранная модель не найдена. Проверьте модель в профиле."
            case .credentials: return "Проверьте API-ключ и права доступа к моделям."
            case .catalog: return "Не удалось получить каталог моделей. Проверьте подключение в редакторе профиля."
            case .http(let code): return "При проверке моделей сервис вернул HTTP \(code)."
            }
        }
    }

    static func verify(_ provider: AIProvider) async throws {
        guard !provider.model.isEmpty else { throw Failure.model }
        let models: [ProviderModel]
        switch provider.kind {
        case .chatgpt:
            models = try await ChatGPTProvider.shared.models(accountID: provider.providerID)
        case .opencode:
            models = try await OpenCodeProvider.models()
        case .openai, .anthropic:
            let request = try catalogRequest(provider)
            let (data, response) = try await session.data(for: request)
            models = try decodeCatalog(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        try validate(provider, models: models)
    }

    static func validate(_ provider: AIProvider, models: [ProviderModel]) throws {
        guard models.contains(where: {
            $0.id == provider.model && (provider.kind != .opencode || $0.providerID == provider.providerID)
        }) else { throw Failure.model }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 15
        config.urlCache = nil
        return URLSession(configuration: config, delegate: ProviderNoRedirects(), delegateQueue: nil)
    }()

    static func catalogRequest(_ provider: AIProvider) throws -> URLRequest {
        var base = try AIProviderURL.validateBase(provider.baseURL)
        while base.hasSuffix("/") { base.removeLast() }
        let anthropic = provider.kind == .anthropic
        let suffix = anthropic ? "/messages" : "/chat/completions"
        if base.hasSuffix(suffix) {
            base.removeLast(suffix.count)
        } else if anthropic && !base.hasSuffix("/v1") {
            base += "/v1"
        }
        guard let url = URL(string: base + "/models") else { throw Failure.catalog }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        if anthropic { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        if let key = AIClient.sanitizedKey(Keychain.value(for: provider.keychainAccount)) {
            request.setValue(anthropic ? key : "Bearer " + key,
                             forHTTPHeaderField: anthropic ? "x-api-key" : "Authorization")
        }
        return request
    }

    static func decodeCatalog(_ data: Data, status: Int) throws -> [ProviderModel] {
        switch status {
        case 200...299: break
        case 401, 403: throw Failure.credentials
        case 404, 405, 501: throw Failure.catalog
        default: throw Failure.http(status)
        }
        struct Catalog: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        guard let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { throw Failure.catalog }
        return catalog.data.map { ProviderModel(id: $0.id, title: $0.id) }
    }
}
