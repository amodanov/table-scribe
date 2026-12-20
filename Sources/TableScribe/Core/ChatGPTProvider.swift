import CryptoKit
import Foundation
import Network
import Security

enum ChatGPTError: LocalizedError {
    case unavailable
    case denied
    case invalidIdentity
    case callback
    case expired
    case plan
    case limit
    case service(Int)
    case response
    case storage
    case revocation

    var errorDescription: String? {
        switch self {
        case .unavailable: return "Сначала войдите в ChatGPT."
        case .denied: return "Вход в ChatGPT отменён или доступ отклонён."
        case .invalidIdentity: return "Не удалось подтвердить аккаунт ChatGPT."
        case .callback: return "Не удалось завершить вход через браузер. Повторите вход."
        case .expired: return "Войдите в ChatGPT повторно."
        case .plan: return "Разрешите TableScribe использовать подписку в окне входа ChatGPT."
        case .limit: return "Достигнут лимит использования ChatGPT. Проверьте раздел Usage в настройках ChatGPT."
        case .service(let status): return "Сервис ChatGPT вернул HTTP \(status)."
        case .response: return "ChatGPT не вернул завершённый ответ."
        case .storage: return "Не удалось сохранить подключение ChatGPT в Keychain."
        case .revocation: return "Локальный выход выполнен. Чтобы отозвать доступ, отключите TableScribe в настройках ChatGPT."
        }
    }
}

struct ProviderModel: Equatable {
    let id: String
    let title: String
    var providerID: String = ""
}

actor ChatGPTProvider {
    static let shared = ChatGPTProvider()
    private static let keychainAccount = "chatgpt-subscription-accounts"
    private static let hostKey = "chatgpt-subscription-host-id"
    private static let issuer = "https://auth.openai.com"
    private static let resource = "https://api.openai.com/v1"
    private static let planScope = "chatgpt.tokens.use.direct"
    private static let dynamicClientID = "dynamic_agent_client"

    struct Account: Equatable {
        let id: String
        let label: String
        let connected: Bool
        let hasPlan: Bool
    }

    private struct Registration: Codable, Equatable {
        let clientID: String
        let subject: String
        let email: String
        var tokens: StoredTokens?

        var account: Account {
            let suffix = clientID.suffix(6)
            let label = email.isEmpty ? "Аккаунт ChatGPT" : email
            return Account(id: clientID, label: "\(label) · \(suffix)", connected: tokens != nil,
                           hasPlan: tokens?.scopes.contains(ChatGPTProvider.planScope) == true)
        }
    }

    private struct StoredTokens: Codable, Equatable {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let expiresAt: Date
        let scopes: Set<String>
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let idToken: String?
        let expiresIn: Double
        let scope: String?
        let tokenType: String

        func store(previous: StoredTokens? = nil) throws -> StoredTokens {
            guard tokenType.lowercased() == "bearer", !accessToken.isEmpty, expiresIn > 0 else {
                throw ChatGPTError.response
            }
            let scopes = scope.map { Set($0.split(separator: " ").map(String.init)) }
            return StoredTokens(accessToken: accessToken, refreshToken: refreshToken ?? previous?.refreshToken,
                                idToken: idToken ?? previous?.idToken, expiresAt: Date().addingTimeInterval(expiresIn),
                                scopes: scopes ?? previous?.scopes ?? [])
        }
    }

    private struct Discovery: Decodable {
        let issuer: String
        let jwksURI: URL
        let revocationEndpoint: URL
        enum CodingKeys: String, CodingKey {
            case issuer
            case jwksURI = "jwks_uri"
            case revocationEndpoint = "revocation_endpoint"
        }
    }

    private struct JWKS: Decodable {
        struct Key: Decodable {
            let kid: String?
            let kty: String
            let n: String?
            let e: String?
        }
        let keys: [Key]
    }

    private struct TokenFailure: Decodable { let error: String }

    private var refreshes: [String: Task<StoredTokens, Error>] = [:]
    private var isSigningIn = false

    func accounts() -> [Account] {
        registrations().values.map(\.account).sorted {
            $0.label.localizedStandardCompare($1.label) == .orderedAscending
        }
    }

    func signIn(accountID: String?, openBrowser: @MainActor (URL) -> Bool) async throws -> Account {
        guard !isSigningIn else { throw ChatGPTError.callback }
        isSigningIn = true
        defer { isSigningIn = false }

        let saved = accountID.flatMap { registrations()[$0] }
        let state = try Self.randomValue()
        let nonce = try Self.randomValue()
        let verifier = try Self.randomValue()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let callback = try await ChatGPTCallback.start(expectedState: state)
        defer { callback.close() }

        let redirect = callback.url.absoluteString
        var query = [
            "client_id": saved?.clientID ?? Self.dynamicClientID, "ext_agent_host_id": hostID(),
            "redirect_uri": redirect, "response_type": "code", "resource": Self.resource,
            "scope": "openid profile email offline_access resource.invoke \(Self.planScope)",
            "state": state, "nonce": nonce, "code_challenge": challenge, "code_challenge_method": "S256",
        ]
        if let saved {
            query["id_token_hint"] = saved.tokens?.idToken
            query["login_hint"] = saved.email.isEmpty ? nil : saved.email
            if !saved.account.hasPlan { query["prompt"] = "consent" }
        } else {
            query["agent_name_hint"] = "TableScribe"
        }
        var authorization = URLComponents(string: Self.issuer + "/api/accounts/authorize")!
        authorization.queryItems = query.sorted(by: { $0.key < $1.key }).map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = authorization.url, await openBrowser(url) else { throw ChatGPTError.callback }

        let result = try await callback.result()
        let clientID = result["client_id"] ?? saved?.clientID
        guard let clientID, !clientID.isEmpty, clientID != Self.dynamicClientID,
              saved == nil || saved?.clientID == clientID,
              let code = result["code"], !code.isEmpty else { throw ChatGPTError.callback }
        let response = try await Self.exchange([
            "grant_type": "authorization_code", "client_id": clientID,
            "code": code, "code_verifier": verifier, "redirect_uri": redirect, "resource": Self.resource,
        ])
        guard let idToken = response.idToken else { throw ChatGPTError.invalidIdentity }
        let identity = try await Self.validateIDToken(idToken, clientID: clientID, nonce: nonce)
        guard saved == nil || saved?.subject == identity.subject else { throw ChatGPTError.invalidIdentity }

        let tokens = try response.store()
        let registration = Registration(clientID: clientID, subject: identity.subject,
                                        email: identity.email, tokens: tokens)
        try save(registration)
        return registration.account
    }

    func signOut(_ id: String) async throws {
        if let refresh = refreshes[id] { _ = try? await refresh.value }
        guard var registration = registrations()[id], let tokens = registration.tokens else { return }
        registration.tokens = nil
        try save(registration)
        guard let refresh = tokens.refreshToken else { return }
        do {
            let discovery = try await Self.discovery()
            var request = Self.form(discovery.revocationEndpoint,
                                    ["token": refresh, "token_type_hint": "refresh_token", "client_id": id])
            request.timeoutInterval = 10
            for attempt in 0..<2 {
                do {
                    let (_, response) = try await Self.session.data(for: request)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    if status == 200 { return }
                    if status < 500 { break }
                } catch {
                    if attempt != 0 { throw error }
                }
                try await Task.sleep(for: .milliseconds(500))
            }
        } catch { throw ChatGPTError.revocation }
        throw ChatGPTError.revocation
    }

    func models(accountID: String) async throws -> [ProviderModel] {
        struct Catalog: Decodable {
            struct Model: Decodable {
                let slug: String
                let displayName: String
                let visibility: String
            }
            let models: [Model]
        }
        for retry in [false, true] {
            var request = URLRequest(url: URL(string: Self.resource + "/models")!)
            request.timeoutInterval = 12
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.setValue("Bearer \(try await accessToken(accountID, forceRefresh: retry))", forHTTPHeaderField: "Authorization")
            let (data, response) = try await Self.session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, !retry { continue }
            try Self.check(status)
            return try Self.decoder().decode(Catalog.self, from: data).models
                .filter { $0.visibility == "list" }
                .map { ProviderModel(id: $0.slug, title: $0.displayName) }
        }
        throw ChatGPTError.expired
    }

    func generate(accountID: String, model: String, system: String, text: String, recordUsage: Bool = false) async throws -> String {
        for retry in [false, true] {
            var request = URLRequest(url: URL(string: Self.resource + "/responses")!)
            request.httpMethod = "POST"
            request.setValue("Bearer \(try await accessToken(accountID, forceRefresh: retry))", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": model, "instructions": system, "input": [["role": "user", "content": text]],
                "stream": true, "store": false,
            ])
            let (input, response) = try await Self.session.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401, !retry { continue }
            if status == 400 || status == 413 {
                var body = Data()
                for try await byte in input {
                    body.append(byte)
                    if body.count >= 16_384 { break }
                }
                if status == 413 || AIClient.isContextErrorResponse(String(decoding: body, as: UTF8.self)) {
                    throw AIClient.AIError.contextLimit
                }
            }
            try Self.check(status)

            var events = ChatGPTResponseEvents(recordUsage: recordUsage)
            for try await line in input.lines {
                try Task.checkCancellation()
                if let answer = try events.consume(line) { return answer }
            }
            throw ChatGPTError.response
        }
        throw ChatGPTError.expired
    }

    func chronicleToken(accountID: String) async throws -> String {
        try await accessToken(accountID, forceRefresh: false)
    }

    private func accessToken(_ id: String, forceRefresh: Bool) async throws -> String {
        guard let registration = registrations()[id], let tokens = registration.tokens else {
            throw ChatGPTError.unavailable
        }
        guard tokens.scopes.contains(Self.planScope) else { throw ChatGPTError.plan }
        if !forceRefresh, tokens.expiresAt.timeIntervalSinceNow > 60 { return tokens.accessToken }
        if let existing = refreshes[id] { return try await existing.value.accessToken }
        guard let refresh = tokens.refreshToken else { throw ChatGPTError.expired }
        let task = Task {
            let response = try await Self.exchange([
                "grant_type": "refresh_token", "client_id": id, "refresh_token": refresh, "resource": Self.resource,
            ])
            let replacement = try response.store(previous: tokens)
            guard var current = registrations()[id], current.tokens == tokens else { throw ChatGPTError.expired }
            current.tokens = replacement
            try save(current)
            guard replacement.scopes.contains(Self.planScope) else { throw ChatGPTError.plan }
            return replacement
        }
        refreshes[id] = task
        defer { refreshes[id] = nil }
        return try await task.value.accessToken
    }

    private func registrations() -> [String: Registration] {
        guard let record = Keychain.value(for: Self.keychainAccount) else { return [:] }
        return (try? JSONDecoder().decode([String: Registration].self, from: Data(record.utf8))) ?? [:]
    }

    private func save(_ registration: Registration) throws {
        var records = registrations()
        records[registration.clientID] = registration
        let value = String(decoding: try JSONEncoder().encode(records), as: UTF8.self)
        Keychain.set(value, for: Self.keychainAccount)
        guard Keychain.value(for: Self.keychainAccount) == value else { throw ChatGPTError.storage }
    }

    private func hostID() -> String {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: Self.hostKey) { return saved }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        defaults.set(id, forKey: Self.hostKey)
        return id
    }

    private static func check(_ status: Int) throws {
        switch status {
        case 200...299: return
        case 401: throw ChatGPTError.expired
        case 403: throw ChatGPTError.plan
        case 429: throw ChatGPTError.limit
        default: throw ChatGPTError.service(status)
        }
    }

    private static func exchange(_ parameters: [String: String]) async throws -> TokenResponse {
        let request = form(URL(string: issuer + "/api/accounts/oauth/token")!, parameters)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 400, (try? JSONDecoder().decode(TokenFailure.self, from: data))?.error == "invalid_grant" {
            throw ChatGPTError.expired
        }
        try check(status)
        return try decoder().decode(TokenResponse.self, from: data)
    }

    private static func form(_ url: URL, _ parameters: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let value = parameters.sorted(by: { $0.key < $1.key }).map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")"
        }.joined(separator: "&")
        request.httpBody = Data(value.utf8)
        return request
    }

    private static func discovery() async throws -> Discovery {
        let (data, response) = try await session.data(from: URL(string: issuer + "/.well-known/openid-configuration")!)
        try check((response as? HTTPURLResponse)?.statusCode ?? 0)
        let document = try JSONDecoder().decode(Discovery.self, from: data)
        guard document.issuer == issuer,
              isAuthorizationEndpoint(document.jwksURI),
              isAuthorizationEndpoint(document.revocationEndpoint) else { throw ChatGPTError.invalidIdentity }
        return document
    }

    private static func isAuthorizationEndpoint(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https",
              components.host == "auth.openai.com" else { return false }
        return components.port == nil && components.user == nil && components.password == nil
    }

    private static func validateIDToken(_ token: String, clientID: String, nonce: String) async throws
        -> (subject: String, email: String) {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, let headerData = Data(base64URL: parts[0]),
              let claimsData = Data(base64URL: parts[1]), let signature = Data(base64URL: parts[2]),
              let header = try JSONSerialization.jsonObject(with: headerData) as? [String: Any],
              header["alg"] as? String == "RS256", let kid = header["kid"] as? String,
              let claims = try JSONSerialization.jsonObject(with: claimsData) as? [String: Any] else {
            throw ChatGPTError.invalidIdentity
        }
        let discovery = try await discovery()
        let (data, response) = try await session.data(from: discovery.jwksURI)
        try check((response as? HTTPURLResponse)?.statusCode ?? 0)
        let keys = try JSONDecoder().decode(JWKS.self, from: data)
        guard let key = keys.keys.first(where: { $0.kid == kid && $0.kty == "RSA" }),
              let n = key.n.flatMap({ Data(base64URL: $0[...]) }),
              let e = key.e.flatMap({ Data(base64URL: $0[...]) }),
              n.count >= 256, !e.isEmpty else { throw ChatGPTError.invalidIdentity }
        let der = asn1(0x30, integer(n) + integer(e))
        let attributes: [String: Any] = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                                        kSecAttrKeyClass as String: kSecAttrKeyClassPublic]
        let signed = Data(parts[0...1].joined(separator: ".").utf8)
        guard let publicKey = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil),
              SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256, signed as CFData,
                                    signature as CFData, nil) else { throw ChatGPTError.invalidIdentity }

        let audiences = (claims["aud"] as? [String]) ?? (claims["aud"] as? String).map { [$0] } ?? []
        let authorizedParty = claims["azp"] as? String
        guard claims["iss"] as? String == issuer, audiences.contains(clientID),
              (authorizedParty == nil && audiences.count == 1) || authorizedParty == clientID,
              claims["nonce"] as? String == nonce,
              let expiration = claims["exp"] as? Double, expiration > Date().timeIntervalSince1970,
              let subject = claims["sub"] as? String, !subject.isEmpty else { throw ChatGPTError.invalidIdentity }
        return (subject, claims["email"] as? String ?? "")
    }

    private static func integer(_ data: Data) -> Data {
        let trimmed = Data(data.drop(while: { $0 == 0 }))
        return asn1(0x02, (trimmed.first ?? 0) >= 0x80 || trimmed.isEmpty ? Data([0]) + trimmed : trimmed)
    }

    private static func asn1(_ type: UInt8, _ body: Data) -> Data {
        if body.count < 128 { return Data([type, UInt8(body.count)]) + body }
        var length = body.count
        var bytes = [UInt8]()
        while length > 0 {
            bytes.insert(UInt8(length & 255), at: 0)
            length >>= 8
        }
        return Data([type, 0x80 | UInt8(bytes.count)] + bytes) + body
    }

    private static func randomValue() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ChatGPTError.callback
        }
        return Data(bytes).base64URL
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 120
        return URLSession(configuration: configuration, delegate: ProviderNoRedirects(), delegateQueue: nil)
    }()
}

struct ChatGPTResponseEvents {
    private var text = ""
    private let recordUsage: Bool

    init(recordUsage: Bool = false) {
        self.recordUsage = recordUsage
    }

    mutating func consume(_ line: String) throws -> String? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = Data(line.dropFirst(5).utf8)
        guard let event = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
              let type = event["type"] as? String else { return nil }
        switch type {
        case "response.output_text.delta":
            text += event["delta"] as? String ?? ""
        case "response.completed":
            if recordUsage { AIClient.logArchiveUsage((event["response"] as? [String: Any])?["usage"]) }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ChatGPTError.response
            }
            return text
        case "error", "response.failed", "response.incomplete":
            if AIClient.isContextErrorResponse(String(decoding: payload, as: UTF8.self)) {
                throw AIClient.AIError.contextLimit
            }
            throw ChatGPTError.response
        default: break
        }
        return nil
    }
}

final class ProviderNoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private extension Data {
    init?(base64URL string: Substring) {
        var base64 = string.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }

    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
