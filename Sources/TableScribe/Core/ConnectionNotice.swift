import Combine
import Foundation

/// Одна группа пересекающихся по времени проверок в главном окне.
struct ConnectionNotice: Equatable {
    enum Phase {
        case checking, success, failure

        var title: String {
            switch self {
            case .checking: "Проверяем…"
            case .success: "Доступен"
            case .failure: "Нет доступа"
            }
        }
    }
    enum Service: Int { case discord, ai }

    struct Row: Identifiable, Equatable {
        let id: Service
        let title: String
        let phase: Phase
    }

    private(set) var rows: [Row] = []
    static let exitDuration: Duration = .milliseconds(190)

    var isChecking: Bool { rows.contains { $0.phase == .checking } }
    var lifetime: Duration? {
        guard !rows.isEmpty, !isChecking else { return nil }
        if rows.contains(where: { $0.phase == .failure }) { return .milliseconds(1600) }
        return rows.count == 1 ? .milliseconds(2350) : .seconds(3)
    }

    private struct Update {
        let service: Service
        let title: String
        let phase: Phase?
    }

    @MainActor
    static func updates(discord: DiscordBotConnection, ai: AIProviderConnection) -> AnyPublisher<Self, Never> {
        let bot = discord.$status.map { status -> Update in
            let phase: Phase? = switch status {
            case .idle, .missingToken: nil
            case .checking: .checking
            case .connected: .success
            case .failed: .failure
            }
            return Update(service: .discord, title: "Бот Discord", phase: phase)
        }
        let provider = ai.$status.map { [weak ai] status -> Update in
            let phase: Phase? = switch status {
            case .idle: nil
            case .checking: .checking
            case .available: .success
            case .failed: .failure
            }
            return Update(service: .ai, title: "AI · " + (ai?.provider?.displayTitle ?? ""), phase: phase)
        }
        return bot.merge(with: provider)
            .scan(Self()) { previous, update in
                var next = previous
                next.apply(update)
                return next
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    private mutating func apply(_ update: Update) {
        if update.phase == .checking {
            // Следующая проверка может начаться до исчезновения прошлого баннера.
            if !isChecking { rows.removeAll() }
        } else if !rows.contains(where: { $0.id == update.service && $0.phase == .checking }) {
            // @Published при подписке отдаёт и сохранённые результаты.
            return
        }
        rows.removeAll { $0.id == update.service }
        if let phase = update.phase {
            rows.append(Row(id: update.service, title: update.title, phase: phase))
            rows.sort { $0.id.rawValue < $1.id.rawValue }
        }
    }
}
