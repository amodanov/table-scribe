import Foundation

/// Реплика из отдельной дорожки. Старые записи истории могут содержать UUID говорящего.
struct SpeakerTurn: Codable, Equatable {
    var profileID: UUID?
    let text: String
    var timing: Timing? = nil
    var sourceName: String? = nil
    var playerName: String? = nil

    struct Timing: Codable, Equatable {
        let start: Double
        let end: Double
    }

    var displayName: String { sourceName ?? "Говорящий не указан" }
}

/// Совместимость со старой историей: из прежнего каталога читаются только подписи и связи ID.
enum LegacyTranscriptNames {
    private struct Label: Decodable {
        let id: UUID
        let number: Int
        let name: String?
        let mergedInto: UUID?
    }

    private static let names: [UUID: Label] = {
        let directory = Paths.support.appendingPathComponent("personas", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        var labels: [UUID: Label] = [:]
        for file in files where file.pathExtension == "json" {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                  let data = try? Data(contentsOf: file),
                  let label = try? decoder.decode(Label.self, from: data), label.id == id else { continue }
            labels[id] = label
        }
        if let data = try? Data(contentsOf: directory.appendingPathComponent(".pending-profiles")),
           let pending = try? decoder.decode([Label].self, from: data) {
            for label in pending { labels[label.id] = label }
        }
        return labels
    }()

    static func resolve(_ turn: SpeakerTurn) -> SpeakerTurn {
        guard turn.sourceName == nil, let original = turn.profileID else { return turn }
        var id = original
        var visited: Set<UUID> = [id]
        while let next = names[id]?.mergedInto, visited.insert(next).inserted { id = next }
        var resolved = turn
        resolved.profileID = id
        resolved.sourceName = (names[id] ?? names[original]).map { $0.name ?? "Неизвестная персона \($0.number)" }
        return resolved
    }
}
