import Foundation

/// User-maintained data lives outside the replaceable search indexes. No
/// catalog file, Discord identifier or unrelated campaign is shared with Codex.
struct CatalogDatabase {
    static let shared = CatalogDatabase(url: Paths.support.appendingPathComponent("catalog.sqlite"))
    let url: URL

    private func transaction<T>(_ body: (SQLiteFile) throws -> T) throws -> T {
        let db = try SQLiteFile(url)
        try db.execute("""
            PRAGMA trusted_schema=OFF;
            PRAGMA secure_delete=ON;
            BEGIN IMMEDIATE;
            CREATE TABLE IF NOT EXISTS imported(kind TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS campaigns(id TEXT PRIMARY KEY,name TEXT,channel TEXT,selected INTEGER);
            CREATE TABLE IF NOT EXISTS vocabulary(term TEXT PRIMARY KEY);
            CREATE TABLE IF NOT EXISTS characters(id TEXT PRIMARY KEY,name TEXT);
            CREATE TABLE IF NOT EXISTS player_groups(id TEXT PRIMARY KEY,nicknames TEXT,characters TEXT);
            CREATE TABLE IF NOT EXISTS assignments(campaign TEXT,participant TEXT,character TEXT,PRIMARY KEY(campaign,participant));
            """)
        do {
            let value = try body(db)
            try db.execute("COMMIT")
            return value
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }

    private func imported(_ table: String, _ db: SQLiteFile) throws -> Bool {
        try !db.rows("SELECT kind FROM imported WHERE kind=?", [table]).isEmpty
    }

    private func mark(_ table: String, _ db: SQLiteFile) throws {
        try db.run("INSERT OR IGNORE INTO imported VALUES(?)", [table])
    }

    func campaigns() throws -> ([Campaign], UUID?)? {
        try transaction { db in
            guard try imported("campaigns", db) else { return nil }
            var selected: UUID?
            let campaigns = try db.rows("SELECT id,name,channel,selected FROM campaigns ORDER BY rowid").map { row in
                guard let id = UUID(uuidString: row[0]) else { throw SQLiteFile.Error.sqlite }
                if row[3] == "1" { selected = id }
                return Campaign(id: id, name: row[1], lastDiscordChannelID: row[2].isEmpty ? nil : row[2])
            }
            return (campaigns, selected)
        }
    }

    func saveCampaigns(_ campaigns: [Campaign], selected: UUID?) throws {
        try transaction { db in
            try db.execute("DELETE FROM campaigns")
            for item in campaigns {
                try db.run("INSERT INTO campaigns VALUES(?,?,?,?)", [item.id.uuidString, item.name,
                           item.lastDiscordChannelID ?? "", item.id == selected ? "1" : "0"])
            }
            try mark("campaigns", db)
        }
    }

    func vocabulary(legacy: [String]) throws -> [String] {
        try transaction { db in
            if try imported("vocabulary", db) {
                return try db.rows("SELECT term FROM vocabulary ORDER BY rowid").map { $0[0] }
            }
            let normalized = SpeechVocabulary.normalize(legacy)
            try writeVocabulary(normalized, db)
            return normalized
        }
    }

    private func writeVocabulary(_ words: [String], _ db: SQLiteFile) throws {
        try db.execute("DELETE FROM vocabulary")
        for word in words { try db.run("INSERT INTO vocabulary VALUES(?)", [word]) }
        try mark("vocabulary", db)
    }

    func saveVocabulary(_ words: [String], saveSettings: () throws -> Void) throws {
        try transaction { db in
            let normalized = SpeechVocabulary.normalize(words)
            if try !imported("vocabulary", db) || db.rows("SELECT term FROM vocabulary ORDER BY rowid").map({ $0[0] }) != normalized {
                try writeVocabulary(normalized, db)
            }
            try saveSettings()
        }
    }

    func characters(legacy: URL) throws -> CharacterStore.Catalog {
        try transaction { db in
            guard try imported("characters", db) else {
                let initial: CharacterStore.Catalog
                do { initial = try JSONDecoder().decode(CharacterStore.Catalog.self, from: Data(contentsOf: legacy)) }
                catch let error as CocoaError where error.code == .fileReadNoSuchFile { initial = .init() }
                try writeCharacters(initial, db)
                return initial
            }
            var result = CharacterStore.Catalog()
            for row in try db.rows("SELECT id,name FROM characters ORDER BY rowid") {
                guard let id = UUID(uuidString: row[0]) else { throw SQLiteFile.Error.sqlite }
                result.characters.append(.init(id: id, name: row[1]))
            }
            for row in try db.rows("SELECT id,nicknames,characters FROM player_groups ORDER BY rowid") {
                guard let id = UUID(uuidString: row[0]) else { throw SQLiteFile.Error.sqlite }
                result.groups.append(.init(id: id,
                    nicknames: try JSONDecoder().decode([String].self, from: Data(row[1].utf8)),
                    characterIDs: try JSONDecoder().decode([UUID].self, from: Data(row[2].utf8))))
            }
            var assignments: [String: [String: UUID]] = [:]
            for row in try db.rows("SELECT campaign,participant,character FROM assignments") {
                guard let id = UUID(uuidString: row[2]) else { throw SQLiteFile.Error.sqlite }
                assignments[row[0], default: [:]][row[1]] = id
            }
            result.discordCharacters = assignments
            return result
        }
    }

    func saveCharacters(_ catalog: CharacterStore.Catalog) throws {
        try transaction { try writeCharacters(catalog, $0) }
    }

    private func writeCharacters(_ catalog: CharacterStore.Catalog, _ db: SQLiteFile) throws {
        try db.execute("DELETE FROM characters; DELETE FROM player_groups; DELETE FROM assignments")
        for item in catalog.characters {
            try db.run("INSERT INTO characters VALUES(?,?)", [item.id.uuidString, item.name])
        }
        for group in catalog.groups {
            try db.run("INSERT INTO player_groups VALUES(?,?,?)", [group.id.uuidString,
                       String(decoding: try JSONEncoder().encode(group.nicknames), as: UTF8.self),
                       String(decoding: try JSONEncoder().encode(group.characterIDs), as: UTF8.self)])
        }
        for (campaign, participants) in catalog.discordCharacters ?? [:] {
            for (participant, character) in participants {
                try db.run("INSERT INTO assignments VALUES(?,?,?)", [campaign, participant, character.uuidString])
            }
        }
        try mark("characters", db)
    }
}
