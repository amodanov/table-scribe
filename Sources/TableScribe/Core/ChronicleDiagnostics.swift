import Combine
import Foundation

/// Only the most recent attempt is kept in memory. Never retain the question,
/// provider account, campaign, paths, response text or raw provider errors.
@MainActor
final class ChronicleDiagnostics {
    static let shared = ChronicleDiagnostics()

    enum Outcome: Equatable {
        case searching, answered, partial, missing, cancelled, limit, timeout
        case invalidAnswer, invalidSource, invalidTool, agent, provider, failed
    }

    struct Snapshot {
        let id: UUID
        let date = Date()
        let started = ProcessInfo.processInfo.systemUptime
        let kind: AIProviderKind
        var sessions: Int?
        var metrics = ChronicleSearch.Metrics()
        var outcome: Outcome = .searching
        var sources: Int?
        var duration: TimeInterval?
        var elapsed: TimeInterval { duration ?? (ProcessInfo.processInfo.systemUptime - started) }
    }

    @Published private(set) var last: Snapshot?

    func begin(_ id: UUID, kind: AIProviderKind) {
        last = Snapshot(id: id, kind: kind)
    }

    func update(_ id: UUID, sessions: Int? = nil, metrics: ChronicleSearch.Metrics? = nil) {
        guard var snapshot = last, snapshot.id == id, snapshot.outcome == .searching else { return }
        if let sessions { snapshot.sessions = sessions }
        if let metrics { snapshot.metrics = metrics }
        last = snapshot
    }

    func finish(_ id: UUID, result: Result<CampaignChronicle.Answer, Error>) {
        guard var snapshot = last, snapshot.id == id, snapshot.outcome == .searching else { return }
        snapshot.duration = snapshot.elapsed
        switch result {
        case .success(let answer):
            snapshot.sources = answer.sources.count
            snapshot.outcome = answer.isEmpty ? .missing : (snapshot.metrics.partial ? .partial : .answered)
        case .failure(let error):
            switch error {
            case is CancellationError: snapshot.outcome = .cancelled
            case CampaignChronicle.Failure.limit: snapshot.outcome = .limit
            case CampaignChronicle.Failure.timeout: snapshot.outcome = .timeout
            case CampaignChronicle.Failure.invalidAnswer: snapshot.outcome = .invalidAnswer
            case CampaignChronicle.Failure.invalidSource: snapshot.outcome = .invalidSource
            case CampaignChronicle.Failure.invalidTool: snapshot.outcome = .invalidTool
            case CampaignChronicle.Failure.agent: snapshot.outcome = .agent
            case CampaignChronicle.Failure.provider, is ChatGPTError, is OpenCodeProvider.Failure,
                 is AIClient.AIError, is URLError: snapshot.outcome = .provider
            default: snapshot.outcome = .failed
            }
        }
        last = snapshot
    }
}
