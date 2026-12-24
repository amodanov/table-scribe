import Foundation

// MARK: - Настройки

enum AIProviderKind: String, Codable, Equatable {
    case opencode
    case chatgpt
    case openai
    case anthropic

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case "opencode": self = .opencode
        case "chatgpt": self = .chatgpt
        case "openai", "direct": self = .openai
        case "anthropic": self = .anthropic
        default: self = .openai
        }
    }

    var usesAPIKey: Bool {
        self == .openai || self == .anthropic
    }
}

/// Именованный профиль AI-провайдера и модели.
/// Для direct-профиля API-ключ хранится в Keychain отдельно.
struct AIProvider: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var kind: AIProviderKind
    var providerID: String
    var model: String
    var baseURL: String

    enum CodingKeys: String, CodingKey {
        case id, name, kind, providerID, model, baseURL
    }

    init(id: UUID = UUID(), name: String, kind: AIProviderKind,
         providerID: String, model: String, baseURL: String) {
        self.id = id
        self.name = name
        self.kind = kind
        self.providerID = providerID
        self.model = model
        self.baseURL = baseURL
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        kind = try c.decodeIfPresent(AIProviderKind.self, forKey: .kind) ?? .opencode
        providerID = try c.decodeIfPresent(String.self, forKey: .providerID) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
    }

    var keychainAccount: String { "ai-provider-\(id.uuidString)" }

    var typeTitle: String {
        switch kind {
        case .opencode: return "OpenCode"
        case .chatgpt: return "ChatGPT · подписка"
        case .openai: return "OpenAI-совместимый"
        case .anthropic: return "Anthropic-совместимый"
        }
    }

    var displayTitle: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? detail : trimmed
    }

    var detail: String {
        switch kind {
        case .opencode:
            let p = providerID.isEmpty ? "?" : providerID
            let m = model.isEmpty ? "?" : model
            return "\(p) / \(m)"
        case .chatgpt:
            return model.isEmpty ? typeTitle : model
        case .openai, .anthropic:
            return model.isEmpty ? baseURL : "\(baseURL) / \(model)"
        }
    }

    static func openCodeDefault() -> AIProvider {
        AIProvider(name: "DeepSeek",
                   kind: .opencode,
                   providerID: "deepseek",
                   model: "deepseek-flash",
                   baseURL: "")
    }
}

struct Settings: Codable, Equatable {
    struct ArchiveProviderSelection: Codable, Equatable {
        var id: UUID?
    }
    enum ChronicleSelection: Codable, Equatable {
        case session, disabled, profile(UUID)
    }
    var chronicleSelection: ChronicleSelection = .session
    var providers: [AIProvider] = []
    var archiveProviderSelection = ArchiveProviderSelection()
    var whisperModelPath = ""
    var whisperModelDirs: [String] = [] // Прежние каталоги, только для совместимости.
    var whisperExternalModelPaths: [String] = []
    var hiddenModelPaths: [String] = []
    var recognitionTechnology: RecognitionTechnology = .whisper
    var fluidModel: FluidModel = .nemotron
    var speechVocabulary: [String] = []
    var useSpeechVocabulary = true

    var recognitionVocabulary: [String] {
        useSpeechVocabulary && (recognitionTechnology == .whisper || fluidModel.supportsVocabulary)
            ? speechVocabulary : []
    }

    var language = "ru"
    var microphone = ""
    var microphoneUID = ""
    // Honor existing opt-outs from the former history page.
    var historyEnabled = true
    var historyArchiveFolder: String?
    var markdownOptions = MarkdownArchive.Options()

    enum CodingKeys: String, CodingKey {
        case providers, archiveProviderSelection, chronicleSelection
        case whisperModelPath, whisperModelDirs, whisperExternalModelPaths, hiddenModelPaths
        case recognitionTechnology, fluidModel, speechVocabulary, useSpeechVocabulary
        case language, microphone, microphoneUID
        case historyEnabled, historyArchiveFolder, markdownOptions
    }

    /// Поля старого формата — только для миграции.
    private enum LegacyKeys: String, CodingKey {
        case provider, model, baseURL, processingMode, useOpenCode, recognitionEngine, improveProviderID
    }

    init() {
        let provider = AIProvider.openCodeDefault()
        providers = [provider]
        archiveProviderSelection.id = provider.id
    }

    var archiveProvider: AIProvider? {
        providers.first { $0.id == archiveProviderSelection.id }
    }

    var chronicleProvider: AIProvider? {
        switch chronicleSelection {
        case .session: return archiveProvider
        case .disabled: return nil
        case .profile(let id): return providers.first { $0.id == id }
        }
    }

    func providerUses(_ id: UUID) -> [String] {
        var uses: [String] = []
        if archiveProviderSelection.id == id && markdownOptions.usesAI { uses.append("Анализ сессии") }
        if chronicleSelection == .profile(id) { uses.append("Летописец") }
        return uses
    }

    func canRemoveProvider(_ id: UUID) -> Bool {
        providerUses(id).isEmpty
    }

    mutating func removeUnusedProviders(_ ids: Set<UUID>) -> Set<UUID> {
        let removed = Set(providers.map(\.id).filter { ids.contains($0) && canRemoveProvider($0) })
        providers.removeAll { removed.contains($0.id) }
        if let archiveID = archiveProviderSelection.id, removed.contains(archiveID) {
            archiveProviderSelection.id = nil
        }
        return removed
    }


    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)


        let decodedProviders = try c.decodeIfPresent([AIProvider].self, forKey: .providers)
        if let decodedProviders {
            providers = decodedProviders
        } else {
            migrateLegacy(decoder)
        }

        whisperModelPath = try c.decodeIfPresent(String.self, forKey: .whisperModelPath) ?? ""
        whisperModelDirs = try c.decodeIfPresent([String].self, forKey: .whisperModelDirs) ?? []
        whisperExternalModelPaths = try c.decodeIfPresent([String].self, forKey: .whisperExternalModelPaths) ?? []
        hiddenModelPaths = try c.decodeIfPresent([String].self, forKey: .hiddenModelPaths) ?? []
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let technology = try c.decodeIfPresent(String.self, forKey: .recognitionTechnology)
        if let technology {
            recognitionTechnology = RecognitionTechnology(rawValue: technology) ?? .whisper
        } else {
            recognitionTechnology = try legacy.decodeIfPresent(String.self, forKey: .recognitionEngine) == "nemotron"
                ? .fluidAudio : .whisper
        }
        fluidModel = FluidModel(rawValue: try c.decodeIfPresent(String.self, forKey: .fluidModel) ?? "") ?? .nemotron
        speechVocabulary = SpeechVocabulary.normalize(try c.decodeIfPresent([String].self, forKey: .speechVocabulary) ?? [])
        useSpeechVocabulary = try c.decodeIfPresent(Bool.self, forKey: .useSpeechVocabulary) ?? true
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? "ru"
        microphone = try c.decodeIfPresent(String.self, forKey: .microphone) ?? ""
        microphoneUID = try c.decodeIfPresent(String.self, forKey: .microphoneUID) ?? ""
        historyEnabled = try c.decodeIfPresent(Bool.self, forKey: .historyEnabled) ?? true
        historyArchiveFolder = try c.decodeIfPresent(String.self, forKey: .historyArchiveFolder)
        markdownOptions = try c.decodeIfPresent(MarkdownArchive.Options.self, forKey: .markdownOptions) ?? .init()

        // Если профиль удалён или JSON частично повреждён — не оставляем
        // несуществующий выбор.
        if let selection = try c.decodeIfPresent(ArchiveProviderSelection.self, forKey: .archiveProviderSelection) {
            archiveProviderSelection = selection
        } else if decodedProviders != nil {
            let previousID = try legacy.decodeIfPresent(UUID.self, forKey: .improveProviderID)
            archiveProviderSelection.id = providers.first { $0.id == previousID && $0.kind != .chatgpt }?.id
        }
        if archiveProvider == nil { archiveProviderSelection.id = nil }
        if c.contains(.chronicleSelection) {
            chronicleSelection = (try? c.decode(ChronicleSelection.self, forKey: .chronicleSelection)) ?? .disabled
            // A missing explicitly chosen provider must never redirect a question to another service.
            if case .profile = chronicleSelection, chronicleProvider == nil { chronicleSelection = .disabled }
        }
    }

    private mutating func migrateLegacy(_ decoder: Decoder) {
        guard let c = try? decoder.container(keyedBy: LegacyKeys.self) else { return }
        let legacyProvider = ((try? c.decodeIfPresent(String.self, forKey: .provider)) ?? nil) ?? "deepseek"
        let legacyModel = ((try? c.decodeIfPresent(String.self, forKey: .model)) ?? nil) ?? "deepseek-flash"
        let legacyBaseURL = ((try? c.decodeIfPresent(String.self, forKey: .baseURL)) ?? nil) ?? ""
        let legacyUseOpenCode = ((try? c.decodeIfPresent(Bool.self, forKey: .useOpenCode)) ?? nil) ?? true
        let legacyModeValue: String? = (try? c.decodeIfPresent(String.self, forKey: .processingMode)) ?? nil
        let legacyMode: String
        if let mode = legacyModeValue {
            legacyMode = mode
        } else if !legacyBaseURL.isEmpty {
            legacyMode = "direct"
        } else if legacyUseOpenCode {
            legacyMode = "opencode"
        } else {
            legacyMode = "off"
        }

        let kind: AIProviderKind = (legacyMode == "direct" || !legacyBaseURL.isEmpty)
            ? .openai
            : .opencode
        let profile = AIProvider(name: "Профиль по умолчанию",
                                 kind: kind,
                                 providerID: legacyProvider,
                                 model: legacyModel,
                                 baseURL: legacyBaseURL)
        providers = [profile]
        archiveProviderSelection.id = profile.id
    }
}

enum SettingsStore {
    static let url = Paths.support.appendingPathComponent("settings.json")

    static func load() -> Settings {
        loadSaved() ?? Settings()
    }

    static func loadSaved() -> Settings? {
        guard let data = try? Data(contentsOf: url) else {
            return nil
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                               ofItemAtPath: url.path)
        guard var settings = try? JSONDecoder().decode(Settings.self, from: data) else {
            return nil
        }

        do { settings.speechVocabulary = try CatalogDatabase.shared.vocabulary(legacy: settings.speechVocabulary) }
        catch { Log.write("catalog: не удалось прочитать словарь"); return nil }
        let raw = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if raw?["providers"] == nil {
            // Старый settings.json: переносим ключ в аккаунт нового профиля.
            if let direct = settings.providers.first(where: { $0.kind == .openai }),
               Keychain.value(for: direct.keychainAccount) == nil,
               let oldKey = Keychain.value(for: Keychain.directAPIKeyAccount),
               !oldKey.isEmpty {
                Keychain.set(oldKey, for: direct.keychainAccount)
            }
            save(settings)
        }
        return settings
    }

    @discardableResult
    static func save(_ settings: Settings) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            var preferences = settings
            preferences.speechVocabulary = []
            let data = try encoder.encode(preferences)
            try CatalogDatabase.shared.saveVocabulary(settings.speechVocabulary) {
                try data.write(to: url, options: .atomic)
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                   ofItemAtPath: url.path)
            return true
        } catch {
            return false
        }
    }
}
