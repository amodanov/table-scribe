import Foundation

struct GameCharacter: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
}

struct PlayerCharacterGroup: Codable, Equatable, Identifiable {
    let id: UUID
    var nicknames: [String]
    var characterIDs: [UUID]

    var title: String { nicknames.joined(separator: ", ") }
}

/// Настройки и окно встречи обращаются к одному хранилищу с главного потока.
final class CharacterStore {
    static let shared = CharacterStore(url: Paths.characters)
    static let didChange = Notification.Name("TableScribeCharactersDidChange")

    private struct Catalog: Codable {
        var characters: [GameCharacter] = []
        var groups: [PlayerCharacterGroup] = []
        var discordCharacters: [String: [String: UUID]]?
    }

    enum Failure: LocalizedError {
        case emptyName, duplicateName, missingRecord, emptyGroup

        var errorDescription: String? {
            switch self {
            case .emptyName: return "Введите имя персонажа."
            case .duplicateName: return "Персонаж с таким именем уже есть в списке."
            case .missingRecord: return "Список изменился. Откройте запись заново."
            case .emptyGroup: return "Укажите хотя бы один никнейм и выберите персонажа."
            }
        }
    }

    private let url: URL
    private var catalog = Catalog()
    private(set) var loadError: Error?
    var characters: [GameCharacter] { catalog.characters }
    var groups: [PlayerCharacterGroup] { catalog.groups }

    init(url: URL) {
        self.url = url
        do {
            catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // Новый каталог.
        } catch {
            loadError = error
        }
    }

    func characters(in group: PlayerCharacterGroup) -> [GameCharacter] {
        let ids = Set(group.characterIDs)
        return characters.filter { ids.contains($0.id) }
    }

    func groups(for nickname: String) -> [PlayerCharacterGroup] {
        let name = Self.trim(nickname)
        return groups.filter { $0.nicknames.contains { Self.matches($0, name) } }
    }

    func discordCharacter(company: UUID, participant: String, nickname: String) -> UUID? {
        let saved = catalog.discordCharacters?[company.uuidString]?[participant]
        if let saved { return characters.contains(where: { $0.id == saved }) ? saved : nil }
        let matches = Set(groups(for: nickname).flatMap { characters(in: $0).map(\.id) })
        return matches.count == 1 ? matches.first : nil
    }

    func assignDiscordCharacter(_ character: UUID?, company: UUID, participant: String) throws {
        if let character, !characters.contains(where: { $0.id == character }) { throw Failure.missingRecord }
        try edit {
            // An explicit choice of no character overrides the nickname association.
            let unassigned = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
            if $0.discordCharacters == nil { $0.discordCharacters = [:] }
            $0.discordCharacters?[company.uuidString, default: [:]][participant] = character ?? unassigned
        }
    }

    func saveCharacter(id: UUID?, name: String) throws {
        let name = Self.trim(name)
        guard !name.isEmpty else { throw Failure.emptyName }
        guard !characters.contains(where: { $0.id != id && Self.matches($0.name, name) }) else {
            throw Failure.duplicateName
        }
        try edit { next in
            if let id {
                guard let index = next.characters.firstIndex(where: { $0.id == id }) else { throw Failure.missingRecord }
                next.characters[index].name = name
            } else {
                next.characters.append(GameCharacter(id: UUID(), name: name))
            }
            next.characters.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    func saveGroup(id: UUID?, nicknames: [String], characterIDs: [UUID]) throws {
        let names = nicknames.reduce(into: [String]()) { result, value in
            let name = Self.trim(value)
            if !name.isEmpty && !result.contains(where: { Self.matches($0, name) }) { result.append(name) }
        }
        guard !names.isEmpty, !characterIDs.isEmpty else { throw Failure.emptyGroup }
        let ids = Set(characterIDs)
        guard ids.isSubset(of: Set(characters.map(\.id))) else { throw Failure.missingRecord }
        let group = PlayerCharacterGroup(id: id ?? UUID(), nicknames: names,
                                         characterIDs: characters.filter { ids.contains($0.id) }.map(\.id))
        try edit { next in
            if let id {
                guard let index = next.groups.firstIndex(where: { $0.id == id }) else { throw Failure.missingRecord }
                next.groups[index] = group
            } else {
                next.groups.append(group)
            }
        }
    }

    func deleteCharacter(_ id: UUID) throws {
        try edit { next in
            next.characters.removeAll { $0.id == id }
            for index in next.groups.indices { next.groups[index].characterIDs.removeAll { $0 == id } }
        }
    }

    func clearCharacters() throws {
        try edit { next in
            next.characters.removeAll()
            for index in next.groups.indices { next.groups[index].characterIDs.removeAll() }
        }
    }

    func deleteGroup(_ id: UUID) throws {
        try edit { $0.groups.removeAll { $0.id == id } }
    }

    func clearGroups() throws {
        try edit { $0.groups.removeAll() }
    }

    private func edit(_ update: (inout Catalog) throws -> Void) throws {
        if let loadError { throw loadError }
        var next = catalog
        try update(&next)
        try JSONEncoder().encode(next).write(to: url, options: .atomic)
        catalog = next
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    static func trim(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedCaseInsensitiveCompare(rhs) == .orderedSame
    }
}
