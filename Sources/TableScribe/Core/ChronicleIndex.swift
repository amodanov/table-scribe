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

    struct Stats {
        var changed = 0
        var rows = 0
        var skipped = 0
        var milliseconds = 0
    }

    @discardableResult
    func prepare(_ archive: CodexArchive, workspace: URL? = nil, rebuild: Bool = false) throws -> Stats {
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
            stats = try Database(staging).update(archive, fresh: previous == nil)
        } catch Database.Error.sqlite where previous != nil {
            try files.removeItem(at: work)
            try files.createDirectory(at: work, withIntermediateDirectories: false)
            stats = try Database(staging).update(archive, fresh: true)
        }
        try Task.checkCancellation()
        let snapshot = try Data(contentsOf: staging)
        if previous != snapshot {
            try snapshot.write(to: target, options: .atomic)
            try ("1:" + SessionAnalysis.digest(snapshot)).write(to: stamp, atomically: true, encoding: .utf8)
        }
        if let workspace {
            try snapshot.write(to: workspace.appendingPathComponent(Self.filename), options: .withoutOverwriting)
        }
        stats.milliseconds = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
        return stats
    }

    private final class Database {
        enum Error: Swift.Error { case sqlite }
        private let db: OpaquePointer
        private var statements: [String: OpaquePointer] = [:]

        init(_ file: URL) throws {
            var handle: OpaquePointer?
            guard sqlite3_open_v2(file.path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
                  let handle else {
                sqlite3_close(handle)
                throw Error.sqlite
            }
            db = handle
        }

        deinit {
            statements.values.forEach { sqlite3_finalize($0) }
            sqlite3_close(db)
        }

        private func execute(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw Error.sqlite }
        }

        private func run(_ sql: String, _ values: [String] = [], row: ((OpaquePointer) -> Void)? = nil) throws {
            var handle = statements[sql]
            if handle == nil {
                guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK else { throw Error.sqlite }
                statements[sql] = handle
            }
            guard let handle, sqlite3_bind_parameter_count(handle) == values.count else { throw Error.sqlite }
            defer { sqlite3_reset(handle); sqlite3_clear_bindings(handle) }
            for (i, value) in values.enumerated() {
                let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
                guard sqlite3_bind_text(handle, Int32(i + 1), value, Int32(value.utf8.count), transient) == SQLITE_OK else {
                    throw Error.sqlite
                }
            }
            var status = sqlite3_step(handle)
            while status == SQLITE_ROW {
                row?(handle)
                status = sqlite3_step(handle)
            }
            guard status == SQLITE_DONE else { throw Error.sqlite }
        }

        func update(_ archive: CodexArchive, fresh: Bool) throws -> Stats {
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
            var stats = Stats()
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
}
