import Foundation

enum TrackRecording {
    static func manifestURL(in directory: URL) -> URL {
        directory.appendingPathComponent("session.json")
    }

    struct Track: Codable {
        let number: Int
        let file: String
        let trackIdentifier: String
        let startedAfterMilliseconds: Int
        var sourceName: String? = nil
        var playerName: String? = nil
    }

    struct Manifest: Codable {
        let id: UUID
        let startedAt: Date
        let endedAt: Date
        let interrupted: Bool
        var tracks: [Track]
        let pauses: [Pause]
        var partyName: String? = nil
        var source: String? = nil
        var interruptionReason: String? = nil
        var campaignID: UUID? = nil

        static func load(from directory: URL) throws -> Manifest {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Manifest.self, from: Data(contentsOf: TrackRecording.manifestURL(in: directory)))
        }

        func save(in directory: URL) throws {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(self).write(to: TrackRecording.manifestURL(in: directory), options: .atomic)
        }
    }

    // Retained in the manifest format so resaving metadata preserves its fields.
    struct Pause: Codable {
        let fromMilliseconds: Int
        let toMilliseconds: Int
    }
}
