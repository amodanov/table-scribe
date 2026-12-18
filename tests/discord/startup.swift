import Combine
import Foundation

@MainActor
private func testConnectionNotices(bot: DiscordSetup.Bot, profile: AIProvider) async {
    var aiCalls = 0
    var botCalls = 0
    let (releaseAI, gate) = AsyncStream<Void>.makeStream()
    let ai = AIProviderConnection { _ in
        aiCalls += 1
        if aiCalls == 1 { for await _ in releaseAI {} }
    }
    let discord = DiscordBotConnection(verify: { _ in
        botCalls += 1
        return bot
    }, fetchAccess: { _, _ in [] })
    var history: [ConnectionNotice] = []
    let subscription = ConnectionNotice.updates(discord: discord, ai: ai)
        .sink { history.append($0) }
    defer { subscription.cancel() }
    let task = ai.check(profile)
    await discord.check()
    precondition(history.last?.rows.map(\.id) == [.discord, .ai])
    precondition(history.last?.rows.map(\.phase) == [.success, .checking])
    precondition(history.last?.rows.map { $0.phase.title } == ["Доступен", "Проверяем…"])
    precondition(history.last?.lifetime == nil)
    await discord.check()
    precondition(history.suffix(2).map { $0.rows.map(\.phase) } == [[.checking, .checking], [.success, .checking]])
    gate.finish()
    await task?.value
    precondition(history.last?.rows.map(\.phase) == [.success, .success])
    precondition(history.last?.rows.map { $0.phase.title } == ["Доступен", "Доступен"])
    precondition(history.last?.lifetime == .seconds(3))

    // Повтор ещё во время показа общего результата. При открытии окна кэш не всплывает.
    var replayed = false
    ConnectionNotice.updates(discord: discord, ai: ai)
        .sink { if !$0.rows.isEmpty { replayed = true } }.cancel()
    precondition(!replayed)
    history.removeAll()
    await discord.check()
    precondition(history.map { $0.rows.map(\.id) } == [[.discord], [.discord]])
    precondition(history.map { $0.rows.map(\.phase) } == [[.checking], [.success]])
    precondition(history.map { $0.rows.map { $0.phase.title } } == [["Проверяем…"], ["Доступен"]])
    precondition(aiCalls == 1 && ai.status == .available)

    history.removeAll()
    ai.retry()
    await ai.check(profile)?.value
    precondition(history.map { $0.rows.map(\.id) } == [[.ai], [.ai]])
    precondition(history.map { $0.rows.map { $0.phase.title } } == [["Проверяем…"], ["Доступен"]])
    precondition(history.last?.rows.first?.title == "AI · " + profile.displayTitle)
    precondition(botCalls == 3 && discord.status.isConnected)

    ai.retry()
    ai.check(nil)
    precondition(history.last?.rows.isEmpty == true)

    let offline = DiscordBotConnection(verify: { _ in throw DiscordSetup.Failure.offline })
    let (afterFailure, failureGate) = AsyncStream<Void>.makeStream()
    let slow = AIProviderConnection { _ in for await _ in afterFailure {} }
    var states: [ConnectionNotice] = []
    let errors = ConnectionNotice.updates(discord: offline, ai: slow)
        .sink { notice in
            states.append(notice)
            if notice.rows.contains(where: { $0.id == .discord && $0.phase == .failure }) {
                failureGate.finish()
            }
        }
    defer { errors.cancel() }
    let target = await StartupSettingsTarget.check(discord: offline, ai: slow, profile: profile) {
        precondition(slow.status == .available)
    }
    precondition(target == .discord)
    precondition(states.contains { $0.rows.map(\.phase) == [.failure, .checking] && $0.lifetime == nil })
    precondition(states.last?.rows.map(\.phase) == [.failure, .success])
    precondition(states.last?.rows.map { $0.phase.title } == ["Нет доступа", "Доступен"])
    precondition(states.last?.lifetime == .milliseconds(1600))
    print("OK: баннер — общая проверка, одиночные повторы Discord и AI, отмена и ранняя ошибка")
}

@MainActor
func testStartupChecks() async throws {
    precondition(Keychain.isTestBackend)
    let bot = DiscordSetup.Bot(id: "1", name: "TableScribe", bot: nil)
    let connected = DiscordBotConnection.Status.connected(bot, .available([]))
    let error = AIProviderConnection.Status.failed("Ошибка")
    precondition(StartupSettingsTarget.resolve(discord: .checking, ai: error) == nil)
    precondition(StartupSettingsTarget.resolve(discord: connected, ai: .checking) == nil)
    precondition(StartupSettingsTarget.resolve(discord: connected, ai: .idle) == nil)
    precondition(StartupSettingsTarget.resolve(discord: connected, ai: .available) == nil)
    precondition(StartupSettingsTarget.resolve(discord: connected, ai: error) == .providers)
    precondition(StartupSettingsTarget.resolve(discord: .failed("Ошибка"), ai: error) == .discord)
    precondition(StartupSettingsTarget.resolve(discord: .missingToken, ai: .checking) == .discord)

    let first = AIProvider.openCodeDefault()
    let second = AIProvider(name: "Другой", kind: .chatgpt, providerID: "test", model: "test", baseURL: "")
    var calls = 0
    var pending: CheckedContinuation<Void, Never>?
    let connection = AIProviderConnection { provider in
        calls += 1
        if provider == first {
            await withCheckedContinuation { pending = $0 }
            throw AIProviderProbe.Failure.model
        }
        if calls == 2 { throw ChatGPTError.expired }
    }
    precondition(connection.check(nil) == nil)
    let stale = connection.check(first)
    while pending == nil { await Task.yield() }
    connection.retry()
    precondition(connection.status == .checking && calls == 1)
    await connection.check(second)?.value
    precondition(connection.status == .failed(ChatGPTError.expired.localizedDescription))
    connection.retry()
    await connection.check(second)?.value
    pending?.resume()
    await stale?.value
    precondition(connection.status == .available && connection.provider == second && calls == 3)
    connection.check(nil)
    precondition(connection.status == .idle && connection.provider == nil)

    Keychain.set("test", for: DiscordRecording.keychainAccount)
    defer { Keychain.delete(account: DiscordRecording.keychainAccount) }
    await testConnectionNotices(bot: bot, profile: second)
    let failedAI = AIProviderConnection { _ in throw ChatGPTError.expired }
    let discord = DiscordBotConnection(verify: { _ in
        // Пока бот ещё подключается, AI успевает вернуть ошибку.
        try await Task.sleep(for: .milliseconds(50))
        precondition(failedAI.status.failed)
        return bot
    }, fetchAccess: { _, _ in [] })
    var notices = 0
    var history: [ConnectionNotice] = []
    let subscription = ConnectionNotice.updates(discord: discord, ai: failedAI)
        .sink { history.append($0) }
    defer { subscription.cancel() }
    let target = await StartupSettingsTarget.check(discord: discord, ai: failedAI, profile: second) {
        notices += 1
        precondition(discord.status.isConnected)
    }
    precondition(target == .providers && notices == 1)
    precondition(history.contains { $0.rows.map(\.phase) == [.checking, .failure] && $0.lifetime == nil })
    precondition(history.last?.rows.map(\.phase) == [.success, .failure])
    precondition(history.last?.rows.map { $0.phase.title } == ["Доступен", "Нет доступа"])
    let changed = await StartupSettingsTarget.check(discord: discord, ai: failedAI, profile: second) {
        failedAI.check(nil)
    }
    precondition(changed == nil)
    let offline = DiscordBotConnection(verify: { _ in throw DiscordSetup.Failure.offline })
    let both = await StartupSettingsTarget.check(discord: offline, ai: failedAI, profile: second) {
        await failedAI.check(second)?.value
    }
    precondition(both == .discord && failedAI.status.failed)
    Keychain.delete(account: DiscordRecording.keychainAccount)
    let missing = await StartupSettingsTarget.check(discord: offline, ai: failedAI, profile: nil) {
        preconditionFailure("При отсутствии токена настройки открываются сразу")
    }
    precondition(missing == .discord && failedAI.status == .idle)

    let catalog = Data(#"{"data":[{"id":"test"}]}"#.utf8)
    let models = try AIProviderProbe.decodeCatalog(catalog, status: 200)
    try AIProviderProbe.validate(second, models: models)
    do {
        try AIProviderProbe.validate(first, models: [.init(id: first.model, title: "", providerID: "other")])
        preconditionFailure("OpenCode должен проверять и провайдера, и модель")
    } catch AIProviderProbe.Failure.model {}
    for (status, expected) in [(401, AIProviderProbe.Failure.credentials), (403, .credentials),
                               (404, .catalog), (200, .catalog), (503, .http(503))] {
        do {
            _ = try AIProviderProbe.decodeCatalog(Data(), status: status)
            preconditionFailure("Ответ не должен считаться успешным")
        } catch let failure as AIProviderProbe.Failure { precondition(failure == expected) }
    }
    var direct = AIProvider(name: "Local", kind: .openai, providerID: "", model: "test",
                            baseURL: "http://localhost:9000/v1/chat/completions/")
    Keychain.set("test-key", for: direct.keychainAccount)
    defer { Keychain.delete(account: direct.keychainAccount) }
    let request = try AIProviderProbe.catalogRequest(direct)
    precondition(request.httpMethod == "GET" && request.httpBody == nil)
    precondition(request.url?.absoluteString == "http://localhost:9000/v1/models")
    precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
    direct.kind = .anthropic
    for suffix in ["", "/v1", "/v1/messages"] {
        direct.baseURL = "https://example.org" + suffix
        let request = try AIProviderProbe.catalogRequest(direct)
        precondition(request.url?.absoluteString == "https://example.org/v1/models")
        precondition(request.value(forHTTPHeaderField: "x-api-key") == "test-key")
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
    }
    direct.baseURL = "http://example.org"
    do {
        _ = try AIProviderProbe.catalogRequest(direct)
        preconditionFailure("Недопустимый URL")
    } catch AIProviderURL.ValidationError.insecureHTTP {}
    print("OK: параллельные проверки Discord и AI, выбор раздела, смена профиля и каталог моделей")
}
