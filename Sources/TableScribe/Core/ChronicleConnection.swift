import Combine
import Foundation

/// Reuse the session catalog check when the same profile serves both roles.
/// Codex isolation readiness is specific to questions and cannot disable summaries.
@MainActor
final class ChronicleConnection: ObservableObject {
    typealias Status = AIProviderConnection.Status
    @Published private(set) var status: Status = .idle
    private(set) var provider: AIProvider?
    private(set) var revision = 0

    private let session: AIProviderConnection
    private let independent: AIProviderConnection
    private var catalog: AIProviderConnection?
    private var subscription: AnyCancellable?
    private var probe: Task<Void, Never>?
    private let verifyCodex: (String) async throws -> Void

    init(session: AIProviderConnection, verify: @escaping (AIProvider) async throws -> Void = AIProviderProbe.verify,
         verifyCodex: @escaping (String) async throws -> Void = CodexChronicle.probe) {
        self.session = session
        self.independent = AIProviderConnection(verify: verify)
        self.verifyCodex = verifyCodex
    }

    func configure(_ profile: AIProvider?, force: Bool = false) {
        let next = profile == session.provider ? session : independent
        if provider == profile, next === catalog {
            if force, next === independent { next.check(profile, force: true) }
            return
        }
        subscription = nil
        probe?.cancel()
        revision += 1
        provider = profile
        catalog = nil
        if next !== independent || profile == nil { independent.check(nil) }
        guard let profile else { status = .idle; return }
        catalog = next
        if next === independent { independent.check(profile, force: force) }
        subscription = next.$status.sink { [weak self, weak next] value in
            guard let self, next?.provider == profile else { return }
            self.reflect(value, profile: profile)
        }
    }

    private func reflect(_ value: Status, profile: AIProvider) {
        revision += 1
        probe?.cancel()
        guard value == .available, profile.kind == .chatgpt else { status = value; return }
        status = .checking
        let current = revision
        probe = Task { [weak self, verifyCodex] in
            let result: Status
            do {
                try await verifyCodex(profile.model)
                result = .available
            } catch {
                result = .failed("Нет доступа к Codex. Проверьте установку ChatGPT.")
            }
            guard !Task.isCancelled, self?.revision == current else { return }
            self?.status = result
        }
    }

    func retry() {
        guard status != .checking else { return }
        catalog?.retry()
    }
}
