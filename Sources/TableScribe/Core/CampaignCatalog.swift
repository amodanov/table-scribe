import Foundation

struct Campaign: Codable, Identifiable {
    let id: UUID
    let name: String
    var lastDiscordChannelID: String?
}

struct CampaignCatalog: Codable {
    static let didChange = Notification.Name("TableScribeCampaignsDidChange")
    private static let key = "tableScribeCampaigns"
    private static let meetingsKey = "partyMeetings"
    private static let placesKey = "partyLauncherPlaces"

    private struct SavedMeetings: Decodable {
        let meetings: [Campaign]
        let selectedID: UUID?
    }

    private struct SavedPlaces: Decodable {
        let links: [String]
        let selectedID: String?
    }

    enum EditingError: LocalizedError {
        case missingName, unavailable

        var errorDescription: String? {
            switch self {
            case .missingName: return "Введите название компании."
            case .unavailable: return "Не удалось сохранить список компаний. Возможно, он был изменён."
            }
        }
    }

    private(set) var campaigns: [Campaign] = []
    private(set) var selectedID: UUID?
    private(set) var loadFailed = false

    private enum CodingKeys: String, CodingKey { case campaigns, selectedID }

    var selected: Campaign? { campaigns.first { $0.id == selectedID } ?? campaigns.first }

    static func load(defaults: UserDefaults = .standard) -> Self {
        let decoder = JSONDecoder()
        do {
            if defaults === UserDefaults.standard, let (campaigns, selected) = try CatalogDatabase.shared.campaigns() {
                var catalog = Self()
                catalog.campaigns = campaigns
                catalog.selectedID = selected
                return catalog
            }
            if let data = defaults.data(forKey: key) {
                let catalog = try decoder.decode(Self.self, from: data)
                if defaults === UserDefaults.standard { try catalog.persist(defaults: defaults) }
                return catalog
            }
            var catalog = Self()
            if let data = defaults.data(forKey: meetingsKey) {
                let previous = try decoder.decode(SavedMeetings.self, from: data)
                catalog.campaigns = previous.meetings
                catalog.selectedID = previous.selectedID
            } else if let data = defaults.data(forKey: placesKey) {
                let previous = try decoder.decode(SavedPlaces.self, from: data)
                var names: Set<String> = []
                for link in previous.links {
                    guard let address = URL(string: link), address.scheme?.lowercased() == "https",
                          address.host != nil else { continue }
                    let name = address.lastPathComponent
                    guard !name.isEmpty, name.utf8.allSatisfy({ (48...57).contains($0) }),
                          names.insert(name).inserted else { continue }
                    let campaign = Campaign(id: UUID(), name: name)
                    catalog.campaigns.append(campaign)
                    if name == previous.selectedID { catalog.selectedID = campaign.id }
                }
            } else {
                return catalog
            }
            try catalog.persist(defaults: defaults)
            defaults.removeObject(forKey: meetingsKey)
            defaults.removeObject(forKey: placesKey)
            return catalog
        } catch {
            var unavailable = Self()
            unavailable.loadFailed = true
            return unavailable
        }
    }

    @discardableResult
    mutating func update(id: UUID?, name: String) throws -> Campaign {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw EditingError.missingName }
        var campaign = Campaign(id: id ?? UUID(), name: name)
        if let id {
            guard let index = campaigns.firstIndex(where: { $0.id == id }) else { throw EditingError.unavailable }
            campaign.lastDiscordChannelID = campaigns[index].lastDiscordChannelID
            campaigns[index] = campaign
        } else {
            campaigns.append(campaign)
        }
        return campaign
    }

    mutating func select(_ campaign: Campaign) {
        guard campaigns.contains(where: { $0.id == campaign.id }) else { return }
        selectedID = campaign.id
    }

    static func rememberDiscordChannel(_ channelID: String, for companyID: UUID,
                                       defaults: UserDefaults = .standard) throws {
        var catalog = load(defaults: defaults)
        guard let index = catalog.campaigns.firstIndex(where: { $0.id == companyID }),
              catalog.campaigns[index].lastDiscordChannelID != channelID else { return }
        catalog.campaigns[index].lastDiscordChannelID = channelID
        try catalog.save(defaults: defaults)
    }

    mutating func remove(_ id: UUID) {
        campaigns.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
    }

    mutating func clear() {
        campaigns.removeAll()
        selectedID = nil
    }

    private func persist(defaults: UserDefaults) throws {
        guard !loadFailed else { throw EditingError.unavailable }
        if defaults === UserDefaults.standard {
            try CatalogDatabase.shared.saveCampaigns(campaigns, selected: selectedID)
        } else {
            defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
        }
    }

    func save(defaults: UserDefaults = .standard) throws {
        if defaults === UserDefaults.standard {
            let previous = try CatalogDatabase.shared.campaigns()?.0 ?? []
            try persist(defaults: defaults)
            for item in campaigns where !previous.contains(where: { $0.id == item.id }) {
                Task(priority: .utility) {
                    do { try await ChronicleIndex.shared.createIfAbsent(item.id) }
                    catch { Log.write("chronicle: не удалось создать индекс кампании") }
                }
            }
        } else { try persist(defaults: defaults) }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
