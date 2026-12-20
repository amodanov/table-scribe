import Foundation

// MARK: - Проверка зависимостей

enum OpenCodeLocator {
    static func find() -> String? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser

        // Сначала стандартные установки, затем PATH, только потом npm-кэш.
        for path in ["/opt/homebrew/bin/opencode", "/usr/local/bin/opencode"] {
            if isSafeExecutable(path) { return path }
        }
        if let path = locateExecutable("opencode"), isSafeExecutable(path) {
            return path
        }

        let base = home.appendingPathComponent(".npm/_npx")
        if let dirs = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) {
            for dir in dirs {
                let path = dir.appendingPathComponent("node_modules/.bin/opencode").path
                if isSafeExecutable(path) { return path }
            }
        }
        return nil
    }

    static func archiveCandidates() -> [String] {
        let installedApp = "/Applications/OpenCode.app/Contents/Resources/opencode-cli"
        let userApp = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/OpenCode.app/Contents/Resources/opencode-cli").path
        let userCLI = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".opencode/bin/opencode").path
        let candidates = [installedApp, userApp, userCLI, "/opt/homebrew/bin/opencode", "/usr/local/bin/opencode"]
            + [locateExecutable("opencode"), find()].compactMap { $0 }
        var seen = Set<String>()
        return candidates.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
            .filter { isSafeExecutable($0) && seen.insert($0).inserted }
    }

    static var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:"
            + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        return environment
    }

    private static func isSafeExecutable(_ path: String) -> Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: path),
              let attrs = try? fm.attributesOfItem(atPath: path),
              let mode = attrs[.posixPermissions] as? NSNumber else { return false }
        // Не запускаем файлы, доступные на запись группе или всем.
        return (mode.intValue & 0o022) == 0
    }

    /// Поиск исполняемого файла в PATH и типовых каталогах Homebrew.
    private static func locateExecutable(_ name: String) -> String? {
        var directories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        directories.append(contentsOf: ["/opt/homebrew/bin", "/usr/local/bin"])
        for directory in directories where !directory.isEmpty {
            let path = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }
}
