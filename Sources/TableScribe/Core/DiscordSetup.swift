import Foundation

/// Настройка через REST без входа в голосовой канал и запуска помощника записи.
struct DiscordSetup {
    struct Bot: Decodable {
        struct User: Decodable {
            let id: String
            let username: String
        }

        let id: String
        let name: String
        let bot: User?
        var displayName: String { bot?.username ?? name }

        var invitation: URL {
            var url = URLComponents()
            url.scheme = "https"
            url.host = "discord.com"
            url.path = "/oauth2/authorize"
            url.queryItems = [
                URLQueryItem(name: "client_id", value: id),
                URLQueryItem(name: "scope", value: "bot"),
                URLQueryItem(name: "integration_type", value: "0"),
                URLQueryItem(name: "permissions", value: String(DiscordSetup.voicePermissions)),
            ]
            return url.url!
        }
    }

    struct VoiceChannel: Identifiable, Equatable {
        let id: String
        let name: String
    }

    struct ServerAccess: Identifiable {
        let id: String
        let name: String
        /// nil означает, что Discord не позволил проверить сервер.
        let channels: [VoiceChannel]?
    }

    enum Failure: LocalizedError {
        case invalidToken, offline, rateLimited, storage, unavailable

        var errorDescription: String? {
            switch self {
            case .invalidToken: return "Discord отклонил токен. Скопируйте его целиком из раздела Bot и вставьте снова."
            case .offline: return "Нет связи с Discord. Проверьте интернет и повторите попытку."
            case .rateLimited: return "Discord временно ограничил число запросов. Повторите проверку позже."
            case .storage: return "Не удалось сохранить токен. Проверьте доступ к Связке ключей macOS и повторите попытку."
            case .unavailable: return "Discord не смог выполнить запрос. Повторите проверку позже."
            }
        }
    }

    private struct GuildSummary: Decodable {
        let id: String
        let name: String
    }

    struct Guild: Decodable {
        struct Role: Decodable {
            let id: String
            let permissions: String
        }

        let ownerId: String
        let roles: [Role]
    }

    private struct Member: Decodable {
        let roles: [String]
    }

    struct Channel: Decodable {
        struct Overwrite: Decodable {
            let id: String
            let type: Int
            let allow: String
            let deny: String
        }

        let id: String
        let type: Int
        let name: String
        let permissionOverwrites: [Overwrite]
    }

    private final class RedirectPolicy: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config, delegate: RedirectPolicy(), delegateQueue: nil)
    }()

    private static let voicePermissions: UInt64 = (1 << 10) | (1 << 20)
    private let token: String

    init(token: String) throws {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure.invalidToken
        }
        self.token = token
    }

    func verifyToken() async throws -> Bot {
        try await get("/applications/@me")
    }

    func checkAccess(for bot: Bot) async throws -> [ServerAccess] {
        let user: Bot.User
        if let configuredUser = bot.bot {
            user = configuredUser
        } else {
            user = try await get("/users/@me")
        }
        let guilds = try await listGuilds()
        var access: [ServerAccess] = []
        for guild in guilds {
            do {
                let info: Guild = try await get("/guilds/\(guild.id)")
                let member: Member = try await get("/guilds/\(guild.id)/members/\(user.id)")
                let channels: [Channel] = try await get("/guilds/\(guild.id)/channels")
                let allowed = Self.allowedChannels(channels, guild: info, guildID: guild.id,
                                                  userID: user.id, roles: Set(member.roles))
                access.append(ServerAccess(id: guild.id, name: guild.name, channels: allowed))
            } catch let error as HTTPError where error.status == 403 || error.status == 404 {
                access.append(ServerAccess(id: guild.id, name: guild.name, channels: nil))
            }
        }
        return access.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func listGuilds() async throws -> [GuildSummary] {
        var guilds: [GuildSummary] = []
        var cursor = "0"
        while true {
            let page: [GuildSummary] = try await get("/users/@me/guilds?limit=200&after=\(cursor)")
            guilds.append(contentsOf: page)
            guard page.count == 200 else { return guilds }
            guard let next = page.compactMap({ UInt64($0.id) }).max(),
                  next > (UInt64(cursor) ?? 0) else { throw Failure.unavailable }
            cursor = String(next)
        }
    }

    // Совпадает с выбором обычных голосовых каналов в помощнике записи.
    static func allowedChannels(_ channels: [Channel], guild: Guild,
                                guildID: String, userID: String, roles: Set<String>) -> [VoiceChannel] {
        let base = guild.roles.reduce(UInt64(0)) { bits, role in
            guard role.id == guildID || roles.contains(role.id) else { return bits }
            return bits | (UInt64(role.permissions) ?? 0)
        }
        return channels.filter { channel in
            guard channel.type == 2 else { return false }
            if guild.ownerId == userID || base & (1 << 3) != 0 { return true }

            var permissions = base
            if let everyone = channel.permissionOverwrites.first(where: { $0.type == 0 && $0.id == guildID }) {
                permissions &= ~(UInt64(everyone.deny) ?? 0)
                permissions |= UInt64(everyone.allow) ?? 0
            }
            var deny: UInt64 = 0
            var allow: UInt64 = 0
            for role in channel.permissionOverwrites where role.type == 0 && roles.contains(role.id) {
                deny |= UInt64(role.deny) ?? 0
                allow |= UInt64(role.allow) ?? 0
            }
            permissions = (permissions & ~deny) | allow
            if let member = channel.permissionOverwrites.first(where: { $0.type == 1 && $0.id == userID }) {
                permissions &= ~(UInt64(member.deny) ?? 0)
                permissions |= UInt64(member.allow) ?? 0
            }
            return permissions & voicePermissions == voicePermissions
        }.map { VoiceChannel(id: $0.id, name: $0.name) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private struct HTTPError: LocalizedError {
        let status: Int
        var errorDescription: String? { Failure.unavailable.errorDescription }
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try Task.checkCancellation()
        guard let url = URL(string: "https://discord.com/api/v10" + path) else { throw Failure.unavailable }
        var request = URLRequest(url: url)
        request.setValue("Bot " + token, forHTTPHeaderField: "Authorization")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        request.setValue("DiscordBot (https://github.com/amodanov/table-scribe, \(version))", forHTTPHeaderField: "User-Agent")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw Failure.offline
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: break
        case 401: throw Failure.invalidToken
        case 429: throw Failure.rateLimited
        case let status?: throw HTTPError(status: status)
        case nil: throw Failure.unavailable
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw Failure.unavailable
        }
    }
}
