import Foundation

/// Source identifiers are local to an answer. Include the exchange and the
/// exact button location so a repeated citation can return focus correctly.
struct ChronicleSourceBrowser {
    enum Location: Hashable {
        case fact(Int)
        case list
    }

    struct Link: Hashable {
        let exchangeID: UUID
        let sourceID: String
        let location: Location
    }

    struct Selection: Equatable {
        let origin: Link
        let sources: [CampaignChronicle.Source]
        private(set) var index: Int

        var source: CampaignChronicle.Source { sources[index] }
        var canGoBack: Bool { index > 0 }
        var canGoForward: Bool { index < sources.count - 1 }

        init?(origin: Link, sources: [CampaignChronicle.Source]) {
            guard let index = sources.firstIndex(where: { $0.id == origin.sourceID }) else { return nil }
            self.origin = origin
            self.sources = sources
            self.index = index
        }

        mutating func move(_ step: Int) {
            guard step == -1 || step == 1, sources.indices.contains(index + step) else { return }
            index += step
        }
    }

    struct SessionKey: Hashable {
        let session: Int
        let date: Date
    }

    struct NumberedSource: Identifiable {
        let number: Int
        let source: CampaignChronicle.Source
        var id: String { source.id }
    }

    struct Group: Identifiable {
        let id: SessionKey
        var sources: [NumberedSource]
    }

    private(set) var expanded = Set<UUID>()
    private(set) var selection: Selection?
    private(set) var returnedLink: Link?

    mutating func toggle(_ exchangeID: UUID) {
        if !expanded.insert(exchangeID).inserted { expanded.remove(exchangeID) }
    }

    mutating func open(_ link: Link, sources: [CampaignChronicle.Source]) {
        guard let selection = Selection(origin: link, sources: sources) else { return }
        self.selection = selection
        returnedLink = nil
    }

    mutating func move(_ step: Int) { selection?.move(step) }

    @discardableResult
    mutating func dismiss() -> Bool {
        guard let selection else { return false }
        returnedLink = selection.origin
        self.selection = nil
        return true
    }

    /// Group sessions in their first appearance order while keeping the numbers
    /// already assigned to citations in the answer and the preview arrows.
    static func groups(_ sources: [CampaignChronicle.Source]) -> [Group] {
        var groups: [Group] = []
        var indices: [SessionKey: Int] = [:]
        for (index, source) in sources.enumerated() {
            let key = SessionKey(session: source.session, date: source.date)
            let row = NumberedSource(number: index + 1, source: source)
            if let group = indices[key] {
                groups[group].sources.append(row)
            } else {
                indices[key] = groups.count
                groups.append(Group(id: key, sources: [row]))
            }
        }
        return groups
    }
}
