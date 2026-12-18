import Foundation
import Darwin

enum MarkdownArchive {
    struct Options: Codable, Equatable {
        var includePlayer = false
        var includeSummary = false
        var classifySpeech = false
        var includeOriginal = false
        var campaignOverview = false
        var keepBeforeAI = false
        static let defaultBatchSize = 20

        var batchSize = defaultBatchSize

        enum CodingKeys: String, CodingKey {
            case includePlayer, includeSummary, classifySpeech, includeOriginal, batchSize, keepBeforeAI, campaignOverview
        }

        init(includePlayer: Bool = false, includeSummary: Bool = false, classifySpeech: Bool = false,
             includeOriginal: Bool = false, batchSize: Int = defaultBatchSize, keepBeforeAI: Bool = false, campaignOverview: Bool = false) {
            self.includePlayer = includePlayer
            self.includeSummary = includeSummary
            self.classifySpeech = classifySpeech
            self.includeOriginal = includeOriginal
            self.campaignOverview = includeSummary && campaignOverview
            self.keepBeforeAI = keepBeforeAI
            self.batchSize = max(1, batchSize)
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            self.init(includePlayer: try values.decodeIfPresent(Bool.self, forKey: .includePlayer) ?? false,
                      includeSummary: try values.decodeIfPresent(Bool.self, forKey: .includeSummary) ?? false,
                      classifySpeech: try values.decodeIfPresent(Bool.self, forKey: .classifySpeech) ?? false,
                      includeOriginal: try values.decodeIfPresent(Bool.self, forKey: .includeOriginal) ?? false,
                      batchSize: try values.decodeIfPresent(Int.self, forKey: .batchSize) ?? Self.defaultBatchSize,
                      keepBeforeAI: try values.decodeIfPresent(Bool.self, forKey: .keepBeforeAI) ?? false,
                      campaignOverview: try values.decodeIfPresent(Bool.self, forKey: .campaignOverview) ?? false)
        }

        var usesAI: Bool { includeSummary || classifySpeech }
    }

    struct Content {
        struct Part: Codable, Equatable {
            enum Kind: String, Codable {
                case action, dialogue, outOfCharacter, unclassified

                var title: String {
                    switch self {
                    case .action: return "Действие персонажа"
                    case .dialogue: return "Речь персонажа"
                    case .outOfCharacter: return "Внеигровое общение"
                    case .unclassified: return "Без разметки"
                    }
                }
            }

            let kind: Kind
            let text: String
        }

        var options = Options()
        var summary: String?
        var classifications: [Int: [Part]] = [:]
    }

    struct Report {
        let folder: URL
        var saved = 0
        var existing = 0
        var failed = 0
        var errorMessage: String?

        mutating func record(_ write: () throws -> Bool) {
            do {
                if try write() { saved += 1 }
                else { existing += 1 }
            } catch {
                failed += 1
                if errorMessage == nil { errorMessage = error.localizedDescription }
            }
        }
    }

    private static let enhancedSuffix = " (AI-enhanced)"

    static func isEnhanced(_ url: URL) -> Bool {
        let stem = url.deletingPathExtension().lastPathComponent
        guard stem.hasSuffix(enhancedSuffix) else { return false }
        let parent = url.deletingLastPathComponent()
        if stem.hasSuffix("-" + parent.lastPathComponent) { return false }
        if sessionNumber(parent) != nil {
            let campaign = parent.deletingLastPathComponent().lastPathComponent
            return !stem.hasSuffix("-" + noteNameComponent(campaign))
        }
        return true
    }

    static func enhancedURL(for url: URL) -> URL {
        let name = url.deletingPathExtension().lastPathComponent + enhancedSuffix + ".md"
        return url.deletingLastPathComponent().appendingPathComponent(name)
    }

    static func export(_ entries: [HistoryEntry], to folder: URL,
                       contents: [UUID: Content] = [:]) -> Report {
        var report = Report(folder: folder)
        for entry in entries {
            let content = contents[entry.id] ?? .init()
            let usesAI = content.options.usesAI
            let base: URL
            do {
                base = try destination(for: entry, in: folder)
            } catch {
                report.record { throw error }
                continue
            }
            if usesAI && content.options.keepBeforeAI {
                let initialFailures = report.failed
                report.record { try save(entry, content: .init(options: content.options), at: base) }
                guard report.failed == initialFailures else { continue }
            }
            let destination = usesAI ? enhancedURL(for: base) : base
            report.record { try saveFinal(entry, content: content, at: destination) }
        }
        return report
    }

    static func dayFolder(for date: Date, in folder: URL) -> URL {
        folder.appendingPathComponent(dateString(date, format: "dd-MM-yyyy"), isDirectory: true)
    }

    static func destination(for entry: HistoryEntry, in folder: URL) throws -> URL {
        let files = FileManager.default
        let legacy = folder.appendingPathComponent(legacyFilename(id: entry.id, date: entry.date))
        if files.fileExists(atPath: legacy.path) { return legacy }

        let party = pathComponent(for: entry.partyName)
        let stamp = dateString(entry.date, format: "dd-MM-yyyy-HH-mm-ss")
        let oldParty = party == "Без компании" && entry.partyName != party ? "Без партии" : party
        let oldDirectory = dayFolder(for: entry.date, in: folder).appendingPathComponent(oldParty)
        let oldStem = stamp + "-" + oldParty
        for stem in [oldStem, oldStem + "-" + entry.id.uuidString] {
            let base = oldDirectory.appendingPathComponent(stem + ".md")
            for candidate in [base, enhancedURL(for: base)] where files.fileExists(atPath: candidate.path) {
                if try sessionID(at: candidate) == entry.id { return base }
            }
        }

        let campaign = folder.appendingPathComponent(party, isDirectory: true)
        do {
            try files.createDirectory(at: campaign, withIntermediateDirectories: false)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {}
        return try withDirectoryLock(campaign) {
            if let owner = entry.campaignID {
                try CampaignChronicle.bind(campaign.standardizedFileURL.resolvingSymlinksInPath(), owner: owner)
            }
            let sessions = try files.contentsOfDirectory(at: campaign, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            var highest = 0
            let marker = sessionMarker(entry.id)
            let safeName = noteNameComponent(party)
            let filename = stamp + "-" + safeName + ".md"
            for session in sessions {
                guard let number = sessionNumber(session) else { continue }
                highest = max(highest, number)
                let values = try session.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                if values.isDirectory == true, values.isSymbolicLink != true,
                   files.fileExists(atPath: session.appendingPathComponent(marker).path) {
                    return session.appendingPathComponent(filename)
                }
            }
            guard highest < Int.max else { throw CocoaError(.fileWriteInvalidFileName) }
            let session = campaign.appendingPathComponent("Сессия \(highest + 1)", isDirectory: true)
            try files.createDirectory(at: session, withIntermediateDirectories: false)
            try Data().write(to: session.appendingPathComponent(marker), options: .withoutOverwriting)
            return session.appendingPathComponent(filename)
        }
    }

    private static func noteNameComponent(_ campaign: String) -> String {
        campaign.components(separatedBy: CharacterSet(charactersIn: "#[]^")).joined(separator: "-")
    }

    private static func sessionMarker(_ id: UUID) -> String { ".tablescribe-" + id.uuidString }

    private static func sessionNumber(_ directory: URL) -> Int? {
        let name = directory.lastPathComponent
        let prefix = "Сессия "
        guard name.hasPrefix(prefix), let n = Int(name.dropFirst(prefix.count)), n > 0 else { return nil }
        return n
    }

    private static func withDirectoryLock<T>(_ directory: URL, _ body: () throws -> T) throws -> T {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        return try body()
    }

    static func updateOverview(for note: URL, id: UUID, options: Options) throws {
        let session = note.deletingLastPathComponent()
        guard options.campaignOverview, options.includeSummary, let number = sessionNumber(session),
              FileManager.default.fileExists(atPath: session.appendingPathComponent(sessionMarker(id)).path),
              try sessionID(at: note) == id else { return }
        let campaign = session.deletingLastPathComponent()
        try withDirectoryLock(campaign) {
            let overview = campaign.appendingPathComponent("Campaign_Plot_Overview.md")
            _ = try writeNew(Data("# Ход компании\n".utf8), at: overview)
            let summary = "Краткий анализ сессии"
            let text = try String(contentsOf: note, encoding: .utf8)
            guard text.components(separatedBy: .newlines).contains("## " + summary) else { return }
            let link = "![[./\(session.lastPathComponent)/\(note.deletingPathExtension().lastPathComponent)#\(summary)]]"
            var document = try String(contentsOf: overview, encoding: .utf8)
            guard !document.components(separatedBy: .newlines).contains(link) else { return }
            let block = "### Сессия \(number)\n\n" + link + "\n"
            let lines = document.components(separatedBy: "\n")
            if let next = lines.firstIndex(where: { line in
                let prefix = "### Сессия "
                return line.hasPrefix(prefix) && (Int(line.dropFirst(prefix.count)) ?? 0) > number
            }) {
                var ordered = lines
                ordered.insert(block + "\n", at: next)
                document = ordered.joined(separator: "\n")
            } else {
                document += (document.hasSuffix("\n") ? "\n" : "\n\n") + block
            }
            try document.write(to: overview, atomically: true, encoding: .utf8)
        }
    }

    private static func dateString(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    static func pathComponent(for party: String?) -> String {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        let safe = (party ?? "").components(separatedBy: forbidden).joined(separator: "-")
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
        var result = ""
        for character in safe.trimmingCharacters(in: trim) {
            if result.utf8.count + String(character).utf8.count > 120 { break }
            result.append(character)
        }
        return result.isEmpty ? "Без компании" : result.trimmingCharacters(in: trim)
    }

    static func legacyFilename(id: UUID, date: Date) -> String {
        let timestamp = ISO8601DateFormatter().string(from: date).replacingOccurrences(of: ":", with: "-")
        return "\(timestamp)_\(id.uuidString).md"
    }

    static func sessionID(at url: URL) throws -> UUID? {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let header = String(decoding: try file.read(upToCount: 4096) ?? Data(), as: UTF8.self)
        let lines = header.split(whereSeparator: \.isNewline)
        guard lines.first == "---" else { return nil }
        for line in lines.dropFirst() {
            if line == "---" { break }
            if line.hasPrefix("session_id:") {
                let value = line.dropFirst("session_id:".count)
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
                return UUID(uuidString: value)
            }
        }
        return nil
    }

    static func save(_ entry: HistoryEntry, content: Content, at url: URL) throws -> Bool {
        try writeNew(Data(render(entry, content: content).utf8), at: url)
    }

    static func saveFinal(_ entry: HistoryEntry, content: Content, at url: URL) throws -> Bool {
        let saved = try save(entry, content: content, at: url)
        try updateOverview(for: url, id: entry.id, options: content.options)
        return saved
    }

    static func writeNew(_ data: Data, at url: URL) throws -> Bool {
        let files = FileManager.default
        let staging = url.deletingLastPathComponent().appendingPathComponent(".tablescribe-\(UUID().uuidString).tmp")
        if files.fileExists(atPath: url.path) { return try existingNote(at: url) }

        try data.write(to: staging, options: .withoutOverwriting)
        defer { try? files.removeItem(at: staging) }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        let result = staging.withUnsafeFileSystemRepresentation { source in
            url.withUnsafeFileSystemRepresentation { target in
                renamex_np(source, target, UInt32(RENAME_EXCL))
            }
        }
        if result == 0 { return true }
        let code = errno
        if code == EEXIST { return try existingNote(at: url) }
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
    }

    private static func existingNote(at url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileWriteFileExists) }
        return false
    }

    static func render(_ entry: HistoryEntry, content: Content = .init()) -> String {
        let date = ISO8601DateFormatter().string(from: entry.date)
        var markdown = """
        ---
        session_id: "\(entry.id.uuidString)"
        recorded_at: \(date)
        tags:
          - tablescribe
        ---

        # Транскрипция сессии

        \(entry.date.formatted(date: .long, time: .shortened))

        """
        if let campaignID = entry.campaignID {
            markdown = markdown.replacingOccurrences(of: "recorded_at: \(date)", with: "recorded_at: \(date)\ncampaign_id: \(campaignID.uuidString)")
        }
        markdown += "\n"
        if content.options.includeSummary, let summary = content.summary, !summary.isEmpty {
            markdown += "\n" + renderSummary(summary)
        }
        markdown += "\n## Реплики\n\n"

        let classifications = content.options.classifySpeech ? content.classifications : [:]

        if let turns = entry.speakerTurns, !turns.isEmpty {
            for (index, turn) in turns.enumerated() {
                var name = turn.displayName
                if content.options.includePlayer, let player = turn.playerName, !player.isEmpty, player != name {
                    name += " (\(player))"
                }
                let id = turn.profileID.map { " · ID `\($0.uuidString)`" } ?? ""
                markdown += "### \(escape(name.components(separatedBy: .newlines).joined(separator: " ")))\(id)\n\n"
                markdown += renderTurn(turn.text, parts: classifications[index], includeOriginal: content.options.includeOriginal)
            }
        } else {
            markdown += "\(escape(entry.text))\n"
        }
        return markdown
    }

    static func renderTurn(_ text: String, parts: [Content.Part]?, includeOriginal: Bool) -> String {
        guard let parts, !parts.isEmpty else { return escape(text) + "\n\n" }
        var result = parts.map { part in
            let prefix = part.kind == .unclassified ? "" : "**\(part.kind.title):** "
            return prefix + escape(part.text) + "\n\n"
        }.joined()
        if includeOriginal, parts.count > 1 || parts.first?.text != text {
            let quote = escape(text).components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
            result += "**Оригинал**\n\n" + quote + "\n\n"
        }
        return result
    }

    static func renderSummary(_ text: String) -> String {
        // Preserve the note hierarchy and keep embeds and links from model output inert.
        let lines = text.components(separatedBy: .newlines).map { raw -> String in
            var line = raw[...]
            var prefix = ""
            let hashes = line.prefix { $0 == "#" }
            if (1...6).contains(hashes.count), line.dropFirst(hashes.count).first == " " {
                prefix = String(repeating: "#", count: max(3, hashes.count)) + " "
                line = line.dropFirst(hashes.count + 1)
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                prefix = "- "
                line = line.dropFirst(2)
            }
            // Only balanced bold spans are active inside a paragraph.
            let spans = line.components(separatedBy: "**")
            let body = spans.count.isMultiple(of: 2)
                ? escape(String(line)) : spans.map(escape).joined(separator: "**")
            return prefix + body
        }
        return "## Краткий анализ сессии\n\n" + lines.joined(separator: "\n") + "\n\n"
    }

    private static func escape(_ text: String) -> String {
        let markup = CharacterSet(charactersIn: "\\`*_{}[]<>#|~=^$%&")
        return text.components(separatedBy: "\n").map { line in
            let plain = line.unicodeScalars.map { markup.contains($0) ? "\\" + String($0) : String($0) }.joined()
            if line.hasPrefix("-") || line.hasPrefix("+") { return "\\" + plain }
            if let marker = plain.range(of: #"^\d{1,9}[.)](?=\s)"#, options: .regularExpression) {
                let suffix = plain.index(before: marker.upperBound)
                return String(plain[..<suffix]) + "\\" + plain[suffix...]
            }
            return plain
        }.joined(separator: "\n")
    }
}
