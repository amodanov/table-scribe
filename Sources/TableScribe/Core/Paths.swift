import Foundation

// MARK: - Пути

enum Paths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
#if TABLE_SCRIBE_TEST_BUILD
        let dir = base.appendingPathComponent("TableScribe-Test", isDirectory: true)
#else
        let dir = base.appendingPathComponent("TableScribe", isDirectory: true)
#endif
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                               ofItemAtPath: dir.path)
        return dir
    }()

    static let state: URL = {
        let dir = support.appendingPathComponent("state", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                               ofItemAtPath: dir.path)
        return dir
    }()

    static var log: URL { state.appendingPathComponent("dictate.log") }
    static var history: URL { support.appendingPathComponent("history.json") }
    static var characters: URL { support.appendingPathComponent("characters.json") }
    static var sessionRecordings: URL { support.appendingPathComponent("meeting-recordings", isDirectory: true) }
    static var commandSearchPath: String {
        "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:" +
            (ProcessInfo.processInfo.environment["PATH"] ?? "")
    }

    static var transcribeScript: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("transcribe-file.sh")
    }
}
