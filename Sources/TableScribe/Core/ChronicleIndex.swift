import Foundation
import SQLite3

/// The database is a disposable local cache. Only closed, verified snapshots
/// are copied to the agent. Its workspace never contains the persistent cache.
actor ChronicleIndex {
    static let shared = ChronicleIndex(directory: Paths.state.appendingPathComponent("chronicle-index", isDirectory: true))
    static let filename = "campaign.sqlite"
    private let directory: URL
    private let files = FileManager.default

    init(directory: URL) { self.directory = directory }

    func createIfAbsent(_ id: UUID) throws {
        let target = directory.appendingPathComponent(id.uuidString + ".sqlite")
        guard !files.fileExists(atPath: target.path) else { return }
        try prepare(CodexArchive(emptyCampaign: id))
    }

    static let didRebuild = Notification.Name("TableScribeChronicleIndexRebuilt")

    /// Hand off the same parsed archive to the panel after background exports.
    struct Update {
        let scope: CampaignChronicle.Scope
        let sessions: [CampaignChronicle.Session]
        let index: Snapshot?
    }

    // Serialize the read and the write so a slow previous export cannot replace a newer snapshot.
    func load(_ scope: CampaignChronicle.Scope, history: [HistoryEntry], rebuild: Bool = false) throws -> Update {
        let sessions = try CampaignChronicle.load(scope)
        let index: Snapshot?
        do {
            let archive = try CodexArchive(sessions: sessions, scope: scope, history: history)
            index = try snapshot(archive, rebuild: rebuild)
        } catch {
            try Task.checkCancellation()
            // History and providers without SQL can still use the Markdown.
            Log.write("chronicle: не удалось подготовить базу реплик")
            index = nil
        }
        return Update(scope: scope, sessions: sessions, index: index)
    }

    struct Stats {
        var changed = 0
        var rows = 0
        var skipped = 0
        var milliseconds = 0
    }

    struct Snapshot {
        let archive: CodexArchive
        let stats: Stats
        let data: Data
        let revision: String
    }

    @discardableResult
    func prepare(_ archive: CodexArchive, workspace: URL? = nil, rebuild: Bool = false) throws -> Stats {
        let result = try snapshot(archive, rebuild: rebuild)
        if let workspace {
            try result.data.write(to: workspace.appendingPathComponent(Self.filename), options: .withoutOverwriting)
        }
        return result.stats
    }

    func snapshot(_ archive: CodexArchive, rebuild: Bool = false) throws -> Snapshot {
        let start = ProcessInfo.processInfo.systemUptime
        try Task.checkCancellation()
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let target = directory.appendingPathComponent(archive.campaignID.uuidString + ".sqlite")
        let stamp = target.appendingPathExtension("sha256")
        let work = directory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: work, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: work) }
        let staging = work.appendingPathComponent(Self.filename)
        // No journal, partially written page, or unverified cache is ever opened.
        let previous: Data? = {
            guard !rebuild, let sum = try? String(contentsOf: stamp, encoding: .utf8),
                  let data = try? Data(contentsOf: target),
                  sum == "1:" + SessionAnalysis.digest(data) else { return nil }
            return data
        }()
        try previous?.write(to: staging)
        var stats: Stats
        do {
            stats = try SQLiteFile(staging).update(archive, fresh: previous == nil)
        } catch SQLiteFile.Error.sqlite where previous != nil {
            try files.removeItem(at: work)
            try files.createDirectory(at: work, withIntermediateDirectories: false)
            stats = try SQLiteFile(staging).update(archive, fresh: true)
        }
        try Task.checkCancellation()
        let snapshot = try Data(contentsOf: staging)
        let revision = SessionAnalysis.digest(snapshot)
        if previous != snapshot {
            try snapshot.write(to: target, options: .atomic)
            try ("1:" + revision).write(to: stamp, atomically: true, encoding: .utf8)
        }
        stats.milliseconds = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
        return Snapshot(archive: archive, stats: stats, data: snapshot, revision: revision)
    }
}

private extension SQLiteFile {
    func update(_ archive: CodexArchive, fresh: Bool) throws -> ChronicleIndex.Stats {
        try execute("PRAGMA trusted_schema=OFF; PRAGMA secure_delete=ON; PRAGMA temp_store=MEMORY; BEGIN")
        if fresh {
            try execute("""
                CREATE TABLE sessions(id TEXT PRIMARY KEY, number INTEGER NOT NULL, date TEXT NOT NULL,
                    summary TEXT NOT NULL, revision TEXT NOT NULL, missing INTEGER NOT NULL);
                CREATE TABLE dialogue(id INTEGER PRIMARY KEY, session_id TEXT NOT NULL, position INTEGER NOT NULL,
                    speaker TEXT NOT NULL, text TEXT NOT NULL, UNIQUE(session_id,position));
                CREATE VIRTUAL TABLE dialogue_fts USING fts5(text, speaker, session_id UNINDEXED, position UNINDEXED,
                    content='dialogue', content_rowid='id', tokenize='unicode61');
                INSERT INTO dialogue_fts(dialogue_fts,rank) VALUES('secure-delete',1);
                CREATE VIEW speakers AS SELECT DISTINCT session_id,speaker FROM dialogue;
                """)
        }
        var stored: [String: String] = [:]
        try run("SELECT id,revision FROM sessions") {
            stored[String(cString: sqlite3_column_text($0, 0))] = String(cString: sqlite3_column_text($0, 1))
        }
        var stats = ChronicleIndex.Stats()
        for (id, revision) in stored where archive.documents[id]?.revision != revision {
            try Task.checkCancellation()
            try run("""
                INSERT INTO dialogue_fts(dialogue_fts,rowid,text,speaker,session_id,position)
                SELECT 'delete',id,text,speaker,session_id,position FROM dialogue WHERE session_id=?
                """, [id])
            try run("DELETE FROM dialogue WHERE session_id=?", [id])
            try run("DELETE FROM sessions WHERE id=?", [id])
            if archive.documents[id] == nil { stats.changed += 1 }
        }
        for (id, doc) in archive.documents {
            try Task.checkCancellation()
            stats.rows += doc.lines.count
            stats.skipped += doc.missing
            guard stored[id] != doc.revision else { continue }
            stats.changed += 1
            try run("INSERT INTO sessions VALUES (?,?,?,?,?,?)",
                    [id, String(doc.number), doc.date.ISO8601Format(), doc.summary, doc.revision, String(doc.missing)])
            for (i, line) in doc.lines.enumerated() {
                if i % 128 == 0 { try Task.checkCancellation() }
                try run("INSERT INTO dialogue(session_id,position,speaker,text) VALUES (?,?,?,?)",
                        [id, String(i + 1), line.speaker ?? "—", line.text])
            }
            try run("""
                INSERT INTO dialogue_fts(rowid,text,speaker,session_id,position)
                SELECT id,text,speaker,session_id,position FROM dialogue WHERE session_id=?
                """, [id])
        }
        if stats.changed > 0 {
            try execute("INSERT INTO dialogue_fts(dialogue_fts,rank) VALUES('integrity-check',1)")
        }
        try execute("COMMIT")
        return stats
    }
}
