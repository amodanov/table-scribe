import Foundation

struct PartyRecording: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let frames: UInt64
    var partyName: String? = nil

    func folder(in root: URL) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }

    func audio(in root: URL) -> URL { folder(in: root).appendingPathComponent("recording.wav") }
}

enum PartyRecordings {
    private static let folderKey = "TableScribePartyAudioFolder"
    private static let manifest = "session.json"

    static var folder: URL? {
        get {
            UserDefaults.standard.string(forKey: folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) }
        }
        set {
            UserDefaults.standard.set(newValue?.path, forKey: folderKey)
        }
    }

    static func list(in root: URL) throws -> [PartyRecording] {
        let files = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                                 options: .skipsHiddenFiles)
        let decoder = JSONDecoder()
        return files.compactMap { folder -> PartyRecording? in
            guard let id = UUID(uuidString: folder.lastPathComponent),
                  let attributes = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  attributes.isDirectory == true, attributes.isSymbolicLink != true,
                  let data = try? Data(contentsOf: folder.appendingPathComponent(manifest)),
                  let party = try? decoder.decode(PartyRecording.self, from: data),
                  party.id == id, party.frames > 0,
                  let audio = try? party.audio(in: root).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
                  audio.isRegularFile == true, audio.isSymbolicLink != true else { return nil }
            return party
        }.sorted { $0.date > $1.date }
    }
}
