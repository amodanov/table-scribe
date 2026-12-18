import Combine
import Foundation

/// Проверяет связь через Discord REST без входа в голосовой канал.
@MainActor
final class DiscordBotConnection: ObservableObject {
    enum Access {
        case available([DiscordSetup.ServerAccess])
        case failed(String)
    }

    enum Status {
        case idle, missingToken, checking, connected(DiscordSetup.Bot, Access), failed(String)

        var isConnected: Bool {
            if case .connected = self { return true }
            return false
        }

        var isChecking: Bool {
            if case .checking = self { return true }
            return false
        }

        var needsSettings: Bool {
            switch self {
            case .missingToken, .failed: return true
            default: return false
            }
        }
    }

    @Published private(set) var status: Status = .idle
    private var verifiedToken: String?
    private let verify: (String) async throws -> DiscordSetup.Bot
    private let fetchAccess: (String, DiscordSetup.Bot) async throws -> [DiscordSetup.ServerAccess]

    init(verify: @escaping (String) async throws -> DiscordSetup.Bot = {
        try await DiscordSetup(token: $0).verifyToken()
    }, fetchAccess: @escaping (String, DiscordSetup.Bot) async throws -> [DiscordSetup.ServerAccess] = {
        try await DiscordSetup(token: $0).checkAccess(for: $1)
    }) {
        self.verify = verify
        self.fetchAccess = fetchAccess
    }

    /// Передаём уже проверенного бота при сохранении нового токена.
    func check(verifiedBot: DiscordSetup.Bot? = nil) async {
        guard !status.isChecking else { return }
        guard let token = Keychain.value(for: DiscordRecording.keychainAccount), !token.isEmpty else {
            verifiedToken = nil
            status = .missingToken
            return
        }

        verifiedToken = nil
        status = .checking
        do {
            let bot: DiscordSetup.Bot
            if let verifiedBot {
                bot = verifiedBot
            } else {
                bot = try await verify(token)
            }
            try Task.checkCancellation()
            let access: Access
            do {
                access = .available(try await fetchAccess(token, bot))
            } catch {
                try Task.checkCancellation()
                if (error as? DiscordSetup.Failure) == .invalidToken { throw error }
                access = .failed(error.localizedDescription)
            }
            try Task.checkCancellation()
            verifiedToken = token
            status = .connected(bot, access)
        } catch is CancellationError {
            status = .idle
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        verifiedToken = nil
        let reason = (error as? DiscordSetup.Failure) == .offline
            ? "Проверьте интернет-соединение и повторите попытку."
            : error.localizedDescription
        status = .failed(reason)
    }

    func tokenForRecording() -> String? {
        guard status.isConnected, let verifiedToken,
              Keychain.value(for: DiscordRecording.keychainAccount) == verifiedToken else { return nil }
        return verifiedToken
    }
}
