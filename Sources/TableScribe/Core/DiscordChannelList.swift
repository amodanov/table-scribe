import Foundation

/// Snapshot of the access check. Search never changes selection or the threshold.
struct DiscordChannelList {
    struct Group: Identifiable {
        let id: String
        let name: String
        let channels: [DiscordSetup.VoiceChannel]
    }

    struct Selection {
        let server: String
        let channel: DiscordSetup.VoiceChannel
        var title: String { "\(server) › \(channel.name)" }
    }

    let groups: [Group]
    let count: Int
    var showsSearch: Bool { count > 8 }

    init(_ servers: [DiscordSetup.ServerAccess]) {
        groups = servers.compactMap { server in
            guard let channels = server.channels, !channels.isEmpty else { return nil }
            return Group(id: server.id, name: server.name, channels: channels)
        }
        count = groups.reduce(0) { $0 + $1.channels.count }
    }

    func selection(preferredID: String?) -> Selection? {
        for group in groups {
            if let channel = group.channels.first(where: { count == 1 || $0.id == preferredID }) {
                return Selection(server: group.name, channel: channel)
            }
        }
        return nil
    }

    func matching(_ text: String) -> [Group] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard showsSearch, !query.isEmpty else { return groups }
        return groups.compactMap { group in
            if group.name.localizedStandardContains(query) { return group }
            let matches = group.channels.filter { $0.name.localizedStandardContains(query) }
            return matches.isEmpty ? nil : Group(id: group.id, name: group.name, channels: matches)
        }
    }
}
