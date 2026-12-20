import AppKit
import Combine
import ServiceManagement
import UniformTypeIdentifiers

// MARK: - Окно настроек

final class SettingsWindow: NSWindowController, NSWindowDelegate {
    private var sidebar: SettingsSidebar!
    private var pageScroll: NSScrollView!
    private var pageDocument: FlippedView!
    private var pageHost: NSView!
    private var pageTitleLabel: NSTextField!
    private var pageSubtitleLabel: NSTextField!
    private var footer: SettingsFooter!
    private var pages: [String: NSView] = [:]
    private var currentTab = "general"
    private var languagePopup: NSPopUpButton!
    private var debugWindow: DebugWindow?
    var debugIsBusy: Bool { debugWindow?.isBusy == true }
    var hasActiveOperations: Bool { !downloads.isEmpty || fluidDownload != nil || debugIsBusy }
    var isCapturingDiscord: () -> Bool = { false }
    private let storageCacheLabel = SettingsText.rowTitle("—")
    private let storageModelsLabel = SettingsText.rowTitle("—")
    private let storageTotalLabel = SettingsText.rowTitle("—")
    private let storageStatus = SettingsText.footnote("")
    private lazy var storageStatusRow: NSView = {
        let content = SettingsContentRow(storageStatus, verticalInset: 8)
        let stack = NSStackView(views: [SettingsSeparatorView(), content])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 0
        stack.isHidden = true
        return stack
    }()
    private lazy var clearCacheButton = storageIconButton("trash", "Удалить временные файлы", #selector(clearCache))
    private lazy var openModelsButton = storageIconButton("chevron.right", "Открыть раздел моделей", #selector(openModelsSection))
    private var storageUsage: SettingsStorage.Usage?
    private var storageRequest: UUID?
    private var lastStorageRefresh = Date.distantPast

    private var launchCheck: NSSwitch!
    private var launchNote: NSTextField!
    private let automaticUpdates = NSSwitch()
    private let automaticUpdatesHint = SettingsText.rowSubtitle("")
    private let updateStatus = SettingsText.rowSubtitle("")
    private lazy var checkUpdatesButton = SettingsText.secondaryButton(
        "Проверить сейчас", target: self, action: #selector(checkUpdatesNow))
    private lazy var updateDetailsButton = SettingsText.secondaryButton(
        "Подробнее", target: self, action: #selector(showUpdateDetails))
    private lazy var updateNotesButton = SettingsText.secondaryButton(
        "Что нового", target: self, action: #selector(showUpdateNotes))
    private var providersGrid: SettingsDataTable!
    private let aiConnection: AIProviderConnection
    private var aiUpdates: AnyCancellable?
    private let chronicleConnection: ChronicleConnection
    private var chronicleUpdates: AnyCancellable?
    private var chronicleSelection: Settings.ChronicleSelection = .session
    private let chroniclePopup = NSPopUpButton()
    private let chronicleStatus = SettingsText.rowSubtitle("")
    private lazy var chronicleCheck = NSButton(title: "Проверить", target: self, action: #selector(checkChronicle))
    private lazy var previewConnection = ChronicleConnection(session: aiConnection)
    private var previewUpdates: AnyCancellable?
    private let aiStatus = SettingsText.rowSubtitle("")
    private lazy var retryAIButton = SettingsText.secondaryButton(
        "Проверить снова", target: self, action: #selector(retryAI))
    private lazy var providerSearch = SettingsDataTable.searchField("Поиск по профилю, типу или модели", delegate: self)
    private lazy var clearProvidersButton = SettingsText.destructiveButton(
        "Очистить профили", target: self, action: #selector(clearProviders))
    private var providerEditor: ProviderEditorWindow?
    private var providers: [AIProvider] = []
    private var providerKeys: [UUID: String] = [:]
    private var loadedProviderKeys: [UUID: String] = [:]
    private var archiveProviderID: UUID?
    private let archiveProviderPopup = NSPopUpButton()
    private var versionLabel: NSTextField!
    private var modelsStack: NSStackView!
    private lazy var modelSearch = SettingsDataTable.searchField("Поиск по названию модели", delegate: self)
    private lazy var clearModelsButton = SettingsText.destructiveButton(
        "Удалить скачанные модели", target: self, action: #selector(clearDownloadedModels))
    private var modelGrid: SettingsDataTable?
    private var modelDirs: [String] = []
    private var externalModelPaths: [String] = []
    private var hiddenModelPaths: [String] = []
    private var selectedModelPath = ""
    private var selectedTechnology: RecognitionTechnology = .whisper
    private var selectedFluidModel: FluidModel = .nemotron
    private let technologyPopup = NSPopUpButton()
    private let modelPopup = NSPopUpButton()
    private let vocabularySwitch = NSSwitch()
    private var useVocabulary = true
    private var recognitionValidationMessage = ""
    private let vocabularyEditor = SpeechVocabularyEditor()
    private var fluidDownload: ASRProcess?
    private var fluidDownloadProgress: Double = 0
    private var downloadingFluidModel: FluidModel?
    private var fluidStatuses: [FluidModel: NSTextField] = [:]
    private var fluidBars: [FluidModel: NSProgressIndicator] = [:]
    private var downloadErrors: [String: String] = [:]
    var onModelRemoved: (() -> Void)?
    private var fluidErrors: [FluidModel: String] = [:]
    private let discordSetup: DiscordSetupPage
    private var archiveFolder: URL?
    private let archiveFolderLabel = SettingsText.footnote("")
    private var archiveOpenButton: NSButton!
    private let archivePlayer = NSSwitch()
    private let campaignOverview = NSSwitch()
    private let archiveSummary = NSSwitch()
    private let archiveBeforeAI = NSSwitch()
    private let archiveOriginal = NSSwitch()
    private let archiveSplit = NSSwitch()
    private let batchSize = NSTextField(string: "")
    private let archiveProviderNote = SettingsText.footnote("Выберите настроенный профиль для анализа сессий.")
    private var downloads: [String: ModelDownloader] = [:]
    private var downloadProgress: [String: Double] = [:]
    private var downloadBars: [String: NSProgressIndicator] = [:]
    private var downloadPercents: [String: NSTextField] = [:]
    private var downloadSpeedLabels: [String: NSTextField] = [:]
    private var downloadSpeeds: [String: Double] = [:]
    private var refreshTimer: Timer?

    private var loadedSettings = Settings()
    private var loadedLaunchAtLogin = false
    private var allowClose = false

    var onSettingsSaved: (() -> Void)?

    private let languages = ["ru", "en", "auto"]

    init(discordConnection: DiscordBotConnection, aiConnection: AIProviderConnection, chronicleConnection: ChronicleConnection) {
        self.chronicleConnection = chronicleConnection
        self.aiConnection = aiConnection
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 780),
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: false)
        window.contentMinSize = NSSize(width: 1020, height: 680)
        window.minSize = NSSize(width: 1020, height: 680)
        window.title = "TableScribe — Настройки"
        window.backgroundColor = SettingsStyle.pageBackground
        window.isReleasedWhenClosed = false
        window.center()
        discordSetup = DiscordSetupPage(connection: discordConnection)
        super.init(window: window)
        window.delegate = self
        build()
        aiUpdates = aiConnection.$status.sink { [weak self] status in
            self?.refreshAIStatus(status)
        }
        chronicleUpdates = chronicleConnection.$status.sink { [weak self] status in
            self?.refreshChronicleStatus(saved: status)
        }
        previewUpdates = previewConnection.$status.sink { [weak self] status in
            self?.refreshChronicleStatus(preview: status)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show() {
        allowClose = false
        loadValues()
        setStorageStatus("")
        refreshStorage(force: true)
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
            guard let self, self.window?.isVisible == true else { timer.invalidate(); return }
            self.refreshStorage()
            self.updateDirtyState()
        }
        let current = window?.contentView?.bounds.size ?? NSSize(width: 1160, height: 780)
        window?.setContentSize(NSSize(width: max(1020, current.width),
                                      height: max(680, current.height)))
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applySavedLanguage(_ language: String) {
        guard window?.isVisible == true else { return }
        let previousIndex = languages.firstIndex(of: loadedSettings.language) ?? 0
        if languagePopup.indexOfSelectedItem == previousIndex {
            languagePopup.selectItem(at: languages.firstIndex(of: language) ?? 0)
        }
        loadedSettings.language = language
        updateDirtyState()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowClose || !hasUnsavedChanges() { return true }
        let alert = NSAlert()
        alert.messageText = "Сохранить изменения?"
        alert.informativeText = "В настройках есть несохранённые изменения."
        alert.addButton(withTitle: "Сохранить")
        alert.addButton(withTitle: "Не сохранять")
        alert.addButton(withTitle: "Отмена")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            saveSettings()
            return false
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    func windowWillClose(_ notification: Notification) {
        previewConnection.configure(nil)
        discordSetup.close()
    }

    func selectTab(_ identifier: String) {
        guard let page = pages[identifier] else { return }
        currentTab = identifier
        footer?.resetButton.isEnabled = !["general", "discord", "characters", "p2c", "campaigns"].contains(identifier)
        let meta = pageMeta(identifier)
        pageTitleLabel?.stringValue = meta.title
        pageSubtitleLabel?.stringValue = meta.subtitle
        sidebar?.select(identifier)

        pageHost?.subviews.forEach { $0.removeFromSuperview() }
        page.translatesAutoresizingMaskIntoConstraints = false
        pageHost?.addSubview(page)
        if let pageHost {
            NSLayoutConstraint.activate([
                page.topAnchor.constraint(equalTo: pageHost.topAnchor),
                page.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor),
                page.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor),
                page.bottomAnchor.constraint(equalTo: pageHost.bottomAnchor)
            ])
        }
        if identifier == "general" { refreshStorage(force: true) }
        pageScroll?.contentView.scroll(to: .zero)
        updateDirtyState()
        window?.contentView?.needsLayout = true
        window?.contentView?.layoutSubtreeIfNeeded()
    }

    private func pageMeta(_ identifier: String) -> (title: String, subtitle: String) {
        switch identifier {
        case "general":
            return ("Основные", "Запуск, архив Markdown, обновления и память.")
        case "discord":
            return ("Discord", "Бот записывает каждого участника голосового канала на отдельную дорожку.")
        case "campaigns":
            return ("Компании", "Сохранённые компании доступны на главном экране.")
        case "campaign-analysis":
            return ("Анализ компании", "Хроника компании по саммари сыгранных сессий.")
        case "party-analysis":
            return ("Анализ сессии", "Модели для саммари, разметки реплик и поиска по хронике.")
        case "models":
            return ("Распознавание", "Технология, язык, модели распознавания и словарь")
        case "characters":
            return ("Список персонажей", "Имена персонажей для расшифровки сессии")
        case "p2c":
            return ("Ассоциации P2C", "Все никнеймы в одной группе связаны со всеми её персонажами")
        case "providers":
            return ("Провайдеры", "Подключения и модели AI-провайдеров")
        default:
            return ("Настройки", "")
        }
    }
    private func build() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true

        sidebar = SettingsSidebar()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        sidebar.onSelect = { [weak self] id in self?.selectTab(id) }
        content.addSubview(sidebar)

        let contentArea = NSView()
        contentArea.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(contentArea)

        let headerHost = NSView()
        headerHost.translatesAutoresizingMaskIntoConstraints = false
        contentArea.addSubview(headerHost)

        pageTitleLabel = SettingsText.pageTitle("")
        pageTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerHost.addSubview(pageTitleLabel)

        pageSubtitleLabel = SettingsText.pageSubtitle("")
        pageSubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        headerHost.addSubview(pageSubtitleLabel)

        pageScroll = NSScrollView()
        pageScroll.hasVerticalScroller = true
        pageScroll.autohidesScrollers = true
        pageScroll.drawsBackground = false
        pageScroll.borderType = .noBorder
        pageScroll.translatesAutoresizingMaskIntoConstraints = false
        contentArea.addSubview(pageScroll)

        pageDocument = FlippedView()
        pageDocument.translatesAutoresizingMaskIntoConstraints = false
        pageHost = NSView()
        pageHost.translatesAutoresizingMaskIntoConstraints = false
        pageDocument.addSubview(pageHost)
        pageScroll.documentView = pageDocument
        let hostWidth = pageHost.widthAnchor.constraint(equalTo: pageDocument.widthAnchor,
                                                        constant: -2 * SettingsStyle.pageInset)
        hostWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            pageDocument.widthAnchor.constraint(equalTo: pageScroll.contentView.widthAnchor),
            pageHost.topAnchor.constraint(equalTo: pageDocument.topAnchor, constant: 8),
            pageHost.bottomAnchor.constraint(equalTo: pageDocument.bottomAnchor, constant: -24),
            pageHost.centerXAnchor.constraint(equalTo: pageDocument.centerXAnchor),
            pageHost.leadingAnchor.constraint(greaterThanOrEqualTo: pageDocument.leadingAnchor,
                                              constant: SettingsStyle.pageInset),
            pageHost.trailingAnchor.constraint(lessThanOrEqualTo: pageDocument.trailingAnchor,
                                              constant: -SettingsStyle.pageInset),
            pageHost.widthAnchor.constraint(lessThanOrEqualToConstant: SettingsStyle.contentMaxWidth),
            hostWidth
        ])

        footer = SettingsFooter()
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.resetButton.target = self
        footer.resetButton.action = #selector(resetDefaults)
        footer.cancelButton.target = self
        footer.cancelButton.action = #selector(cancel)
        footer.saveButton.target = self
        footer.saveButton.action = #selector(saveSettings)
        contentArea.addSubview(footer)

        let hiddenVersion = SampleAccessLabel(labelWithString: "")
        hiddenVersion.onOpen = { [weak self] in self?.showDebugWindow() }
        hiddenVersion.identifier = NSUserInterfaceItemIdentifier("settings-version")
        versionLabel = hiddenVersion
        versionLabel.font = .systemFont(ofSize: 10)
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(versionLabel)
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        versionLabel.stringValue = "v\(version)"

        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: content.topAnchor),
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: SettingsStyle.sidebarWidth),

            contentArea.topAnchor.constraint(equalTo: content.topAnchor),
            contentArea.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor),
            contentArea.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            contentArea.bottomAnchor.constraint(equalTo: content.bottomAnchor),

            headerHost.topAnchor.constraint(equalTo: contentArea.topAnchor, constant: 22),
            headerHost.centerXAnchor.constraint(equalTo: contentArea.centerXAnchor),
            headerHost.widthAnchor.constraint(equalTo: pageHost.widthAnchor),

            pageTitleLabel.topAnchor.constraint(equalTo: headerHost.topAnchor),
            pageTitleLabel.leadingAnchor.constraint(equalTo: headerHost.leadingAnchor),
            pageTitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerHost.trailingAnchor),

            pageSubtitleLabel.topAnchor.constraint(equalTo: pageTitleLabel.bottomAnchor, constant: 3),
            pageSubtitleLabel.leadingAnchor.constraint(equalTo: pageTitleLabel.leadingAnchor),
            pageSubtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: headerHost.trailingAnchor),
            pageSubtitleLabel.bottomAnchor.constraint(equalTo: headerHost.bottomAnchor),

            pageScroll.topAnchor.constraint(equalTo: pageSubtitleLabel.bottomAnchor, constant: 10),
            pageScroll.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
            pageScroll.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor),
            pageScroll.bottomAnchor.constraint(equalTo: footer.topAnchor),

            footer.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: contentArea.bottomAnchor),
            footer.heightAnchor.constraint(equalToConstant: 52),

            versionLabel.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 18),
            versionLabel.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -12)
        ])

        pages["general"] = buildGeneral()
        pages["discord"] = discordSetup
        pages["models"] = buildModels()
        pages["providers"] = buildProviders()
        pages["characters"] = CharacterCatalogView(.characters)
        pages["p2c"] = CharacterCatalogView(.associations)
        pages["campaigns"] = CampaignsView()
        let overviewCard = SettingsCard()
        overviewCard.addRow(archiveOption(campaignOverview, title: "Включить анализ компании",
            subtitle: "Добавлять ссылки на саммари в Campaign_Plot_Overview.md. Доступно, когда в разделе «Анализ сессии» включено саммари."))
        pages["campaign-analysis"] = SettingsSection(title: "Хроника", card: overviewCard)
        pages["party-analysis"] = buildPartyAnalysisPage()
        selectTab("general")
    }

    private func updateDirtyState() {
        guard footer != nil else { return }
        let dirty = hasUnsavedChanges()
        footer.dirtyLabel.isHidden = !dirty
        footer.cancelButton.isEnabled = currentTab != "discord" || dirty
        footer.saveButton.isEnabled = currentTab != "discord" || dirty
    }


    // MARK: - General

    private func buildGeneral() -> NSView {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = SettingsStyle.sectionSpacing

        launchCheck = NSSwitch()
        launchCheck.identifier = NSUserInterfaceItemIdentifier("launch-at-login")
        launchNote = SettingsText.footnote("")
        launchNote.textColor = .systemOrange
        launchNote.isHidden = true
        let launchCard = SettingsCard()
        launchCard.addRow(SettingsRow(title: "Запускать при входе",
                                      subtitle: "TableScribe будет доступен сразу после входа в систему.",
                                      subtitleView: launchNote,
                                      trailing: [launchCheck]))

        root.addArrangedFullWidth(SettingsSection(title: "Запуск", card: launchCard))
        root.addArrangedFullWidth(buildArchiveSection())
        root.addArrangedFullWidth(buildUpdatesSection())
        root.addArrangedFullWidth(buildStorageSection())
        return root
    }

    private func buildUpdatesSection() -> SettingsSection {
        automaticUpdates.target = self
        automaticUpdates.action = #selector(toggleAutomaticUpdates)
        automaticUpdates.identifier = NSUserInterfaceItemIdentifier("automatic-updates")
        updateDetailsButton.bezelColor = .controlAccentColor
        let card = SettingsCard()
        card.addRow(SettingsRow(title: "Проверять обновления автоматически",
                                subtitleView: automaticUpdatesHint, trailing: [automaticUpdates]))
        card.addRow(SettingsRow(title: "Версия \(UpdateCoordinator.shared.installedVersion)",
                                subtitleView: updateStatus,
                                trailing: [updateNotesButton, checkUpdatesButton, updateDetailsButton],
                                subtitleWidth: 288))
        refreshUpdates()
        return SettingsSection(title: "Обновления", card: card)
    }

    func refreshUpdates() {
        let updates = UpdateCoordinator.shared
        automaticUpdates.state = updates.automaticChecks ? .on : .off
        automaticUpdatesHint.stringValue = updates.automaticChecks
            ? "При запуске и открытии главного окна, не чаще раза в 4 часа."
            : "Обновления проверяются вручную."
        updateStatus.stringValue = updates.status
        let failed = updates.phase == .checkFailed || updates.phase == .installFailed
        updateStatus.textColor = failed ? .systemOrange : .secondaryLabelColor
        checkUpdatesButton.isEnabled = updates.canCheck
        updateNotesButton.isEnabled = updates.canCheck || updates.phase == .checking
        updateDetailsButton.isHidden = updates.release == nil
        updateDetailsButton.isEnabled = updates.canCheck
    }

    @objc private func toggleAutomaticUpdates() {
        UpdateCoordinator.shared.setAutomaticChecks(automaticUpdates.state == .on)
    }

    @objc private func checkUpdatesNow() { UpdateCoordinator.shared.checkManually(fromMenu: false) }
    @objc private func showUpdateNotes() { UpdateCoordinator.shared.showChangelog() }
    @objc private func showUpdateDetails() { UpdateCoordinator.shared.showDetails(.settings) }

    private func buildStorageSection() -> SettingsSection {
        let card = SettingsCard()
        for label in [storageCacheLabel, storageModelsLabel, storageTotalLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 13, weight: label === storageTotalLabel ? .semibold : .regular)
        }
        card.addRow(SettingsRow(title: "Кеш приложения", subtitle: "Временные файлы, которые TableScribe может создать снова.",
                                 trailing: [storageCacheLabel, clearCacheButton]))
        card.addRow(SettingsRow(title: "Скачанные модели", subtitle: "Модели Whisper и FluidAudio в хранилище TableScribe.",
                                 trailing: [storageModelsLabel, openModelsButton]))
        let totalSlot = NSView()
        totalSlot.widthAnchor.constraint(equalToConstant: 24).isActive = true
        card.addRow(SettingsRow(title: "Всего", trailing: [storageTotalLabel, totalSlot], verticalInset: 8))
        card.addRow(storageStatusRow, separated: false)
        updateStorageActions()
        return SettingsSection(title: "Память", note: "Место на диске, которое занимают кеш и скачанные модели.", card: card)
    }

    private var canClearStorage: Bool {
        !hasActiveOperations && !UpdateCoordinator.shared.isInstalling
    }

    private func updateStorageActions() {
        let available = canClearStorage && storageRequest == nil
        let cacheIsEmpty = storageUsage?.cache == 0
        clearCacheButton.isEnabled = available && (storageUsage?.cache ?? 0) > 0
        if !canClearStorage {
            clearCacheButton.toolTip = "Дождитесь завершения распознавания, загрузки или обновления."
        } else if cacheIsEmpty {
            clearCacheButton.toolTip = "Кеш пуст"
        } else {
            clearCacheButton.toolTip = "Удалить временные файлы"
        }
    }

    private func refreshStorage(force: Bool = false) {
        guard currentTab == "general" else { return }
        updateStorageActions()
        guard force || (storageRequest == nil && Date().timeIntervalSince(lastStorageRefresh) >= 5) else { return }
        let token = UUID()
        storageRequest = token
        lastStorageRefresh = Date()
        updateStorageActions()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let usage = SettingsStorage.measure()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.storageRequest == token else { return }
                self.storageRequest = nil
                self.storageUsage = usage
                self.storageCacheLabel.stringValue = Self.storageSize(usage.cache)
                self.storageModelsLabel.stringValue = Self.storageSize(usage.models)
                self.storageTotalLabel.stringValue = Self.storageSize(usage.total)
                let measurementError = "Не удалось подсчитать размер полностью"
                if ["", measurementError].contains(self.storageStatus.stringValue) {
                    self.setStorageStatus(usage.total == nil ? measurementError : "")
                }
                self.updateStorageActions()
            }
        }
    }

    private static func storageSize(_ bytes: Int64?) -> String {
        guard let bytes else { return "—" }
        return bytes == 0 ? "0 МБ" : WhisperSize.text(bytes)
    }

    private func storageIconButton(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
        let button = SettingsIconButton(title: "", target: self, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .light))
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = SettingsStyle.iconRest
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        return button
    }

    private func setStorageStatus(_ text: String) {
        storageStatus.stringValue = text
        storageStatusRow.isHidden = text.isEmpty
    }

    @objc private func clearCache() { clearStorage() }

    @objc private func openModelsSection() { selectTab("models") }

    private func clearStorage() {
        guard canClearStorage else {
            setStorageStatus("Дождитесь завершения распознавания, загрузки или обновления.")
            updateStorageActions()
            return
        }
        if let error = SettingsStorage.clearCache() {
            setStorageStatus("Не удалось очистить всё. \(error.localizedDescription)")
        } else {
            setStorageStatus("Кеш очищен")
        }
        refreshStorage(force: true)
    }
    // MARK: - Providers

    private func buildProviders() -> NSView {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = SettingsStyle.sectionSpacing

        let connectionCard = SettingsCard()
        connectionCard.addRow(SettingsRow(title: "AI-профиль сессии", subtitleView: aiStatus,
                                          trailing: [retryAIButton], subtitleWidth: 470))
        root.addArrangedFullWidth(connectionCard)
        let add = SettingsText.secondaryButton("Добавить провайдера", target: self, action: #selector(addProvider))
        providersGrid = SettingsDataTable("AI-провайдеры", columns: [
            .init(id: "name", title: "Профиль", width: 243),
            .init(id: "type", title: "Тип", width: 125),
            .init(id: "model", title: "Модель", width: 165),
            .init(id: "actions", title: "Действия", width: 98, fixed: true)
        ], height: 190, actions: [clearProvidersButton])
        root.addArrangedFullWidth(SettingsSection(title: "AI-провайдеры",
                                                  note: "Профиль анализа сессий можно сменить в разделе «Анализ сессии».",
                                                  card: SettingsDataTable.section(providerSearch, grid: providersGrid, actions: [add])))
        refreshProvidersList()
        return root
    }

    @objc private func retryAI() { aiConnection.retry() }

    private func refreshAIStatus(_ status: AIProviderConnection.Status) {
        retryAIButton.isEnabled = false
        aiStatus.textColor = .secondaryLabelColor
        guard let profile = providers.first(where: { $0.id == archiveProviderID }) else {
            aiStatus.stringValue = "Профиль не выбран."
            return
        }
        guard profile == aiConnection.provider, providerKeys[profile.id] == loadedProviderKeys[profile.id] else {
            aiStatus.stringValue = "\(profile.displayTitle) · Сохраните настройки для проверки подключения."
            return
        }
        retryAIButton.isEnabled = status != .checking
        let detail: String
        switch status {
        case .idle: detail = "Подключение не проверено."
        case .checking: detail = "Проверяем…"
        case .available: detail = "Модель доступна в каталоге."
        case .failed(let reason):
            aiStatus.textColor = .systemOrange
            detail = reason
        }
        aiStatus.stringValue = "\(profile.displayTitle) · \(detail)"
    }

    private var providerSettingsDraft: Settings {
        var settings = loadedSettings
        settings.providers = providers
        settings.archiveProviderSelection.id = archiveProviderID
        settings.chronicleSelection = chronicleSelection
        settings.markdownOptions.includeSummary = archiveSummary.state == .on
        settings.markdownOptions.classifySpeech = archiveSplit.state == .on
        return settings
    }

    private func providerCells(_ provider: AIProvider, uses: [String], canRemove: Bool) -> [NSView] {
        let edit = modelControl("pencil", "Редактировать «\(provider.displayTitle)»",
                                provider.id.uuidString, #selector(editProviderRow(_:)))
        let delete = modelControl("trash", "Удалить «\(provider.displayTitle)»",
                                  provider.id.uuidString, #selector(deleteProviderRow(_:)))
        let assigned = uses.joined(separator: " · ")
        delete.isEnabled = canRemove
        delete.contentTintColor = .systemRed
        if !canRemove {
            delete.toolTip = "Снимите назначение в разделе «Анализ сессии»"
        }
        let actions = NSStackView(views: [edit, delete])
        actions.spacing = 4
        return [
            uses.isEmpty ? SettingsDataTable.padded(SettingsDataTable.label(provider.displayTitle))
                : modelText(provider.displayTitle, assigned),
            SettingsDataTable.padded(SettingsDataTable.label(provider.typeTitle)),
            SettingsDataTable.padded(SettingsDataTable.label(provider.model)),
            SettingsDataTable.padded(actions, layout: .trailing)
        ]
    }

    @objc private func editProviderRow(_ sender: NSButton) {
        guard let id = providerID(from: sender) else { return }
        editProvider(id: id)
    }

    private func refreshProvidersList() {
        guard let providersGrid else { return }
        refreshAIStatus(aiConnection.status)
        let visible = providers.filter { SettingsDataTable.matches(providerSearch.stringValue,
            in: $0.displayTitle, $0.typeTitle, $0.model) }
        let draft = providerSettingsDraft
        let rows = visible.map { ($0, draft.providerUses($0.id)) }
        providersGrid.showRows(rows.map { providerCells($0.0, uses: $0.1, canRemove: draft.canRemoveProvider($0.0.id)) },
                               heights: rows.map { $0.1.isEmpty ? 28 : 44 })
        providersGrid.showCount(providers.count, visible: visible.count, empty: providers.isEmpty
                               ? "Провайдеры не добавлены." : "Совпадений не найдено.")
        clearProvidersButton.isEnabled = providers.contains { draft.canRemoveProvider($0.id) }
    }

    private func refreshProviderMenus() {
        archiveProviderPopup.removeAllItems()
        archiveProviderPopup.addItem(withTitle: "Не выбран")
        for provider in providers {
            archiveProviderPopup.addItem(withTitle: "\(provider.displayTitle) — \(provider.detail)")
            archiveProviderPopup.lastItem?.representedObject = provider.id
        }
        let index = archiveProviderPopup.itemArray.firstIndex {
            ($0.representedObject as? UUID) == archiveProviderID
        } ?? 0
        archiveProviderPopup.selectItem(at: index)
        archiveProviderPopup.isEnabled = !providers.isEmpty
        chroniclePopup.removeAllItems()
        chroniclePopup.addItems(withTitles: ["Как для анализа сессии", "Не выбран"])
        for provider in providers {
            let name = provider.name.isEmpty ? provider.detail : provider.name
            let item = NSMenuItem(title: "\(provider.typeTitle) · \(name)", action: nil, keyEquivalent: "")
            item.representedObject = provider.id
            item.toolTip = provider.detail
            chroniclePopup.menu?.addItem(item)
        }
        switch chronicleSelection {
        case .session: chroniclePopup.selectItem(at: 0)
        case .disabled: chroniclePopup.selectItem(at: 1)
        case .profile(let id):
            chroniclePopup.selectItem(at: chroniclePopup.itemArray.firstIndex { ($0.representedObject as? UUID) == id } ?? 1)
        }
        refreshChronicleStatus()
        updateArchiveControls()
    }

    @objc private func addProvider() {
        let provider = AIProvider(name: "",
                                  kind: .opencode,
                                  providerID: "deepseek",
                                  model: "deepseek-flash",
                                  baseURL: "")
        showProviderEditor(provider, apiKey: "")
    }

    private func editProvider(id: UUID) {
        guard let provider = providers.first(where: { $0.id == id }) else { return }
        showProviderEditor(provider, apiKey: providerKeys[id] ?? "")
    }

    @objc private func deleteProviderRow(_ sender: NSButton) {
        guard let id = providerID(from: sender), providerSettingsDraft.canRemoveProvider(id),
              let provider = providers.first(where: { $0.id == id }) else { return }
        confirmProviderDeletion([id], title: "Удалить «\(provider.displayTitle)»?",
            detail: "Профиль, его назначения и API-ключ будут удалены после сохранения настроек.", button: "Удалить")
    }

    @objc private func clearProviders() {
        let draft = providerSettingsDraft
        let ids = Set(providers.filter { draft.canRemoveProvider($0.id) }.map(\.id))
        guard !ids.isEmpty else { return }
        confirmProviderDeletion(ids, title: "Очистить профили?",
            detail: "После сохранения удалятся профили, доступные для удаления, их назначения и ключи. Очистка затронет и профили, скрытые поиском.",
            button: "Очистить")
    }

    private func confirmProviderDeletion(_ ids: Set<UUID>, title: String, detail: String, button: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: "Отмена")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        var draft = providerSettingsDraft
        let removed = draft.removeUnusedProviders(ids)
        providers = draft.providers
        archiveProviderID = draft.archiveProviderSelection.id
        for id in removed { providerKeys.removeValue(forKey: id) }
        refreshProvidersList()
        refreshProviderMenus()
        updateDirtyState()
    }

    private func providerID(from sender: NSButton) -> UUID? {
        guard let raw = sender.identifier?.rawValue else { return nil }
        return UUID(uuidString: raw)
    }

    private func showProviderEditor(_ provider: AIProvider, apiKey: String) {
        let existingNames = Set(providers
            .filter { $0.id != provider.id }
            .map(\.name))
        let editor = ProviderEditorWindow(provider: provider,
                                          apiKey: apiKey,
                                          existingNames: existingNames)
        editor.onChatGPTAccountChanged = { [weak self] id in
            guard let self else { return }
            if let active = self.aiConnection.provider, active.kind == .chatgpt, active.providerID == id {
                self.aiConnection.check(active, force: true)
            }
            if let search = self.chronicleConnection.provider, search != self.aiConnection.provider,
               search.kind == .chatgpt, search.providerID == id {
                self.chronicleConnection.configure(search, force: true)
            }
            self.previewConnection.configure(nil)
        }
        editor.onSave = { [weak self] updated, key in
            guard let self else { return }
            let wasEmpty = self.providers.isEmpty
            if let index = self.providers.firstIndex(where: { $0.id == updated.id }) {
                self.providers[index] = updated
            } else {
                self.providers.append(updated)
            }
            self.providerKeys[updated.id] = updated.kind.usesAPIKey ? key : ""

            if wasEmpty {
                self.archiveProviderID = updated.id
            }
            self.refreshProvidersList()
            self.refreshProviderMenus()
            self.updateDirtyState()
        }
        providerEditor = editor
        guard let editorWindow = editor.window else { return }
        NSApp.activate(ignoringOtherApps: true)
        editorWindow.center()
        editorWindow.makeKeyAndOrderFront(nil)
        NSApp.runModal(for: editorWindow)
        providerEditor = nil
    }

    // MARK: - Архив сессий

    private func buildArchiveSection() -> SettingsSection {
        archiveFolderLabel.maximumNumberOfLines = 1
        archiveFolderLabel.alignment = .left
        archiveFolderLabel.lineBreakMode = .byTruncatingMiddle
        archiveFolderLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let hint = SettingsText.footnote("Для каждой компании создаётся папка с пронумерованными сессиями")
        hint.alignment = .left
        let details = NSStackView()
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 2
        details.addArrangedFullWidth(hint)
        details.addArrangedFullWidth(archiveFolderLabel)
        let choose = SettingsText.secondaryButton("Выбрать папку…", target: self, action: #selector(chooseArchiveFolder))
        archiveOpenButton = SettingsText.secondaryButton("Открыть папку", target: self, action: #selector(openArchiveFolder))
        let destination = SettingsCard()
        destination.addRow(SettingsRow(title: "Папка для Markdown", subtitleView: details,
                                       trailing: [choose, archiveOpenButton], subtitleWidth: 350))
        refreshArchiveFolder()
        return SettingsSection(title: "Архив Markdown", card: destination)
    }

    private func buildPartyAnalysisPage() -> NSView {
        let root = NSStackView()
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = SettingsStyle.sectionSpacing

        archiveProviderPopup.target = self
        archiveProviderPopup.action = #selector(archiveProviderChanged)
        archiveProviderPopup.setAccessibilityLabel("AI-профиль сессии")
        archiveProviderPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 330).isActive = true

        batchSize.delegate = self
        batchSize.alignment = .right
        batchSize.setAccessibilityLabel("Реплик в пакете")
        batchSize.widthAnchor.constraint(equalToConstant: 72).isActive = true

        let model = SettingsCard()
        model.addRow(SettingsRow(title: "AI-профиль сессии", subtitle: "Одна модель для саммари и разметки.",
                                 trailing: [archiveProviderPopup]))
        root.addArrangedFullWidth(SettingsSection(title: "Модель", card: model))

        chroniclePopup.target = self
        chroniclePopup.action = #selector(chronicleProviderChanged)
        chroniclePopup.setAccessibilityLabel("Профиль поиска")
        chroniclePopup.widthAnchor.constraint(equalToConstant: 256).isActive = true
        chroniclePopup.cell?.lineBreakMode = .byTruncatingTail
        let search = SettingsCard()
        search.addRow(SettingsRow(title: "Профиль поиска", subtitle: "Только по Markdown выбранной компании.",
                                  trailing: [chroniclePopup]))
        search.addRow(SettingsRow(title: "Подключение", subtitleView: chronicleStatus, trailing: [chronicleCheck]))
        root.addArrangedFullWidth(SettingsSection(title: "Летописец", card: search))

        let tasks = SettingsCard()
        tasks.addRow(archiveOption(archiveSummary, title: "Добавлять саммари сессии",
                                   subtitle: "Результат появится в начале заметки."))
        tasks.addRow(archiveOption(archivePlayer, title: "Сохранять имя игрока рядом с именем персонажа",
                                   subtitle: "Например, Уилл Ривергрин (Алексей)."))
        tasks.addRow(archiveOption(archiveSplit, title: "Размечать реплики игроков",
                                   subtitle: "Действия персонажа, его речь и внеигровое общение."))
        tasks.addRow(archiveOption(archiveOriginal, title: "Сохранять оригинал транскрибации игрока",
                                   subtitle: "Исходный текст появится под репликой, если модель разделила её или изменила оформление."))
        tasks.addRow(SettingsRow(title: "Реплик в пакете",
                                 subtitle: "Сколько последовательных реплик отправлять за один запрос разметки.",
                                 trailing: [batchSize]))
        tasks.addRow(archiveOption(archiveBeforeAI, title: "Сохранять файл до AI обработки",
                                   subtitle: "Исходная заметка и отдельный файл с суффиксом (AI-enhanced)."))
        let section = SettingsSection(title: "Задачи анализа", card: tasks)
        section.addArrangedFullWidth(archiveProviderNote)
        root.addArrangedFullWidth(section)
        return root
    }

    private func showMarkdownMessage(_ text: String) {
        let alert = NSAlert()
        alert.messageText = text
        if let window, window.isVisible { alert.beginSheetModal(for: window) }
        else { alert.runModal() }
    }

    private func archiveOption(_ toggle: NSSwitch, title: String, subtitle: String) -> SettingsRow {
        toggle.target = self
        toggle.action = #selector(archiveOptionsChanged)
        return SettingsRow(title: title, subtitle: subtitle, trailing: [toggle], subtitleWidth: 560)
    }

    @objc private func chooseArchiveFolder() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = "Папка архива TableScribe"
        panel.prompt = "Выбрать"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = archiveFolder
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let folder = panel.url else { return }
            self.archiveFolder = folder.standardizedFileURL
            self.refreshArchiveFolder()
            self.updateDirtyState()
        }
    }

    @objc private func openArchiveFolder() {
        guard let archiveFolder else { return }
        if !NSWorkspace.shared.open(archiveFolder), let window {
            let alert = NSAlert()
            alert.messageText = "Не удалось открыть папку Markdown."
            alert.informativeText = archiveFolder.path
            alert.beginSheetModal(for: window)
        }
    }

    private func refreshArchiveFolder() {
        archiveFolderLabel.stringValue = archiveFolder?.path ?? "Папка не выбрана"
        archiveFolderLabel.toolTip = archiveFolder?.path
        archiveOpenButton?.isEnabled = archiveFolder != nil
    }

    @objc private func archiveOptionsChanged() {
        updateArchiveControls()
        refreshProvidersList()
        updateDirtyState()
    }

    @objc private func chronicleProviderChanged() {
        switch chroniclePopup.indexOfSelectedItem {
        case 0: chronicleSelection = .session
        case 1: chronicleSelection = .disabled
        default:
            guard let id = chroniclePopup.selectedItem?.representedObject as? UUID else { return }
            chronicleSelection = .profile(id)
        }
        refreshChronicleStatus()
        refreshProvidersList()
        updateDirtyState()
    }

    private func canCheckChronicle(_ profile: AIProvider) -> Bool {
        loadedSettings.providers.contains(profile) && providerKeys[profile.id] == loadedProviderKeys[profile.id]
    }

    @objc private func checkChronicle() {
        guard let profile = providerSettingsDraft.chronicleProvider else { selectTab("providers"); return }
        guard canCheckChronicle(profile) else { return }
        if profile == chronicleConnection.provider { chronicleConnection.retry() }
        else if profile == previewConnection.provider { previewConnection.retry() }
        else { previewConnection.configure(profile) }
    }

    private func refreshChronicleStatus(saved: ChronicleConnection.Status? = nil,
                                        preview: ChronicleConnection.Status? = nil) {
        chroniclePopup.isEnabled = true
        chronicleStatus.textColor = .secondaryLabelColor
        chronicleCheck.isEnabled = true
        chronicleCheck.title = "Проверить"
        guard let profile = providerSettingsDraft.chronicleProvider else {
            chronicleStatus.stringValue = "Настройте AI-профиль для вопросов."
            chronicleCheck.title = "Настроить AI"
            return
        }
        guard canCheckChronicle(profile) else {
            chronicleStatus.stringValue = "Сохраните настройки для проверки подключения."
            chronicleCheck.isEnabled = false
            return
        }
        let status: ChronicleConnection.Status
        if profile == chronicleConnection.provider { status = saved ?? chronicleConnection.status }
        else if profile == previewConnection.provider { status = preview ?? previewConnection.status }
        else { status = .idle }
        switch status {
        case .idle: chronicleStatus.stringValue = "Подключение не проверено."
        case .checking:
            chroniclePopup.isEnabled = false
            chronicleCheck.isEnabled = false
            chronicleStatus.stringValue = "Проверяем…"
        case .available:
            chronicleStatus.textColor = .systemGreen
            let name = profile.kind == .chatgpt ? "Codex" : profile.typeTitle
            chronicleStatus.stringValue = "\(name) доступен"
        case .failed(let reason):
            chronicleStatus.textColor = .systemOrange
            chronicleStatus.stringValue = reason
            chronicleCheck.title = "Проверить снова"
        }
    }

    @objc private func archiveProviderChanged() {
        archiveProviderID = archiveProviderPopup.selectedItem?.representedObject as? UUID
        refreshChronicleStatus()
        updateArchiveControls()
        refreshProvidersList()
        updateDirtyState()
    }

    private func updateArchiveControls() {
        let provider = providers.first { $0.id == archiveProviderID }
        let configured = provider?.isConfiguredForArchive == true
        campaignOverview.isEnabled = archiveSummary.state == .on
        if !campaignOverview.isEnabled { campaignOverview.state = .off }
        archiveSummary.isEnabled = configured
        archiveSplit.isEnabled = configured
        let splitsSpeech = configured && archiveSplit.state == .on
        archiveOriginal.isEnabled = splitsSpeech
        batchSize.isEnabled = splitsSpeech
        archiveProviderNote.isHidden = configured
    }

    private func loadPartyAnalysisOptions(_ options: MarkdownArchive.Options) {
        archivePlayer.state = options.includePlayer ? .on : .off
        campaignOverview.state = options.campaignOverview ? .on : .off
        archiveBeforeAI.state = options.keepBeforeAI ? .on : .off
        archiveSummary.state = options.includeSummary ? .on : .off
        archiveOriginal.state = options.includeOriginal ? .on : .off
        archiveSplit.state = options.classifySpeech ? .on : .off
        batchSize.stringValue = String(options.batchSize)
        updateArchiveControls()
    }

    // MARK: - Модели

    private func buildModels() -> NSView {
        languagePopup = NSPopUpButton()
        languagePopup.addItems(withTitles: ["Русский", "English", "Авто"])
        languagePopup.setAccessibilityLabel("Язык распознавания")
        technologyPopup.addItems(withTitles: RecognitionTechnology.allCases.map(\.title))
        technologyPopup.setAccessibilityLabel("Технология распознавания")
        technologyPopup.autoenablesItems = false
        technologyPopup.target = self
        technologyPopup.action = #selector(changeRecognitionTechnology)
        technologyPopup.item(at: 1)?.isEnabled = FluidModelStore.supported
        if !FluidModelStore.supported { technologyPopup.item(at: 1)?.title += " · требуется Apple Silicon" }

        modelPopup.target = self
        modelPopup.action = #selector(changeRecognitionModel)
        modelPopup.autoenablesItems = false
        modelPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 330).isActive = true
        vocabularySwitch.target = self
        vocabularySwitch.action = #selector(toggleVocabulary)

        modelsStack = NSStackView()
        modelsStack.orientation = .vertical
        modelsStack.alignment = .width
        modelsStack.spacing = SettingsStyle.sectionSpacing
        return modelsStack
    }

    private func refreshModels() {
        guard modelsStack != nil else { return }

        for sub in modelsStack.arrangedSubviews {
            modelsStack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }
        technologyPopup.selectItem(at: RecognitionTechnology.allCases.firstIndex(of: selectedTechnology) ?? 0)

        let languageNote: String
        if selectedTechnology == .whisper {
            languageNote = "Язык — подсказка модели. Для русской речи с английскими терминами сравните «Русский» и «Авто» на своём голосе."
        } else if selectedFluidModel == .nemotron {
            languageNote = "Язык задаёт подсказку потоковой модели. Для смешанной русско-английской речи начните с «Авто»."
        } else {
            languageNote = "Здесь выбор языка ограничивает алфавит: «Русский» — кириллица, English — латиница. Для русского с английскими словами выберите «Авто», чтобы снять это ограничение."
        }

        let engineCard = SettingsCard()
        engineCard.addRow(SettingsRow(title: "Технология распознавания",
                                      subtitle: "Определяет доступные модели. Распознавание идёт локально.",
                                      trailing: [technologyPopup],
                                      subtitleWidth: 300))
        let installed = updateRecognitionModelMenu()
        let modelNote: String
        if !installed {
            modelNote = "Скачайте модель в таблице ниже."
        } else if modelPopup.selectedItem?.representedObject == nil {
            modelNote = "Выбранная модель недоступна. Выберите установленную модель."
        } else {
            modelNote = "Модели, доступные на этом Mac."
        }
        engineCard.addRow(SettingsRow(title: "Модель распознавания", subtitle: modelNote,
                                      trailing: [modelPopup], subtitleWidth: 300))
        engineCard.addRow(SettingsRow(title: "Язык распознавания",
                                      subtitle: languageNote,
                                      trailing: [languagePopup],
                                      subtitleWidth: 300))
        let supportsVocabulary = installed && modelPopup.selectedItem?.representedObject != nil
            && (selectedTechnology == .whisper || selectedFluidModel.supportsVocabulary)
        vocabularySwitch.isEnabled = supportsVocabulary
        vocabularySwitch.state = supportsVocabulary && useVocabulary ? .on : .off
        let vocabularyHint: String
        if modelPopup.selectedItem?.representedObject == nil {
            vocabularyHint = "Доступно после выбора модели с поддержкой словаря."
        } else {
            vocabularyHint = supportsVocabulary ? "Подсказывает модели имена и термины из таблицы ниже."
                : "Выбранная модель не поддерживает словарь."
        }
        let vocabularyRow = SettingsRow(title: "Использовать словарь", subtitle: vocabularyHint,
                                        trailing: [vocabularySwitch], subtitleWidth: 300)
        vocabularyRow.alphaValue = supportsVocabulary ? 1 : 0.62
        engineCard.addRow(vocabularyRow)
        addSection(SettingsSection(title: "Настройки распознавания", card: engineCard))
        vocabularyEditor.updateUsage(vocabularySwitch.state == .on)

        if !recognitionValidationMessage.isEmpty {
            addSectionFootnote(SettingsText.footnote(recognitionValidationMessage))
        }

        addModelTable()
        addSection(vocabularyEditor)
    }

    private func addSection(_ view: NSView) {
        modelsStack.addArrangedSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: modelsStack.widthAnchor).isActive = true
    }

    private func addSectionFootnote(_ view: NSView) {
        let wrapper = NSStackView()
        wrapper.orientation = .vertical
        wrapper.alignment = .leading
        wrapper.addArrangedFullWidth(view)
        modelsStack.addArrangedSubview(wrapper)
        wrapper.widthAnchor.constraint(equalTo: modelsStack.widthAnchor).isActive = true
    }

    private func updateRecognitionModelMenu() -> Bool {
        let options: [(title: String, id: String)]
        let selected: String?
        if selectedTechnology == .whisper {
            let found = knownWhisperModels()
            let grouped = Dictionary(grouping: found) { $0.catalogModel?.title ?? $0.fileName }
            options = found.map { file in
                let name = file.catalogModel?.title ?? file.fileName
                let title = grouped[name, default: []].count > 1 ? "\(name) · \(file.path)" : name
                return (title, file.path)
            }
            selected = selectedModelPath.isEmpty
                ? WhisperModelStore.autoSelect(from: found)?.path
                : URL(fileURLWithPath: selectedModelPath).standardizedFileURL.path
        } else {
            options = FluidModel.allCases.filter { FluidModelStore.installed($0) }.map { ($0.title, $0.rawValue) }
            selected = selectedFluidModel.rawValue
        }
        modelPopup.removeAllItems()
        if !options.contains(where: { $0.id == selected }) {
            modelPopup.addItem(withTitle: options.isEmpty ? "Нет установленных моделей" : "Выберите установленную модель")
            modelPopup.lastItem?.isEnabled = false
        }
        for option in options {
            modelPopup.addItem(withTitle: option.title)
            modelPopup.lastItem?.representedObject = option.id
        }
        let selectedItem = modelPopup.itemArray.first { ($0.representedObject as? String) == selected }
        modelPopup.select(selectedItem ?? modelPopup.item(at: 0))
        modelPopup.isEnabled = !options.isEmpty
        return !options.isEmpty
    }

    private func addModelTable() {
        let folder = SettingsText.secondaryButton("Открыть папку моделей", target: self, action: #selector(openModelsFolder))
        let add = SettingsText.secondaryButton("Добавить модель…", target: self, action: #selector(addModelFile))
        add.isEnabled = selectedTechnology == .whisper
        if !add.isEnabled { add.toolTip = "Вручную можно добавить только файл Whisper." }

        let table = SettingsDataTable("Модели", columns: [
            .init(id: "model", title: "Модель", width: 280),
            .init(id: "size", title: "Размер", width: 94, fixed: true, headerAlignment: .right),
            .init(id: "status", title: "Состояние", width: 155, fixed: true),
            .init(id: "actions", title: "Действия", width: 112, fixed: true, headerAlignment: .right)
        ], rowHeight: 60, height: SettingsStyle.tablePanelHeight + 60 * 6.5, actions: [clearModelsButton, folder])
        modelGrid = table
        addSection(SettingsSection(title: "Модели", card: SettingsDataTable.section(modelSearch, grid: table, actions: [add])))
        renderModelRows()
    }

    private func renderModelRows() {
        guard let modelGrid else { return }
        downloadBars.removeAll()
        downloadPercents.removeAll()
        downloadSpeedLabels.removeAll()
        fluidStatuses.removeAll()
        fluidBars.removeAll()
        let query = modelSearch.stringValue
        let count: Int
        let rows: [[NSView]]
        if selectedTechnology == .whisper {
            let found = knownWhisperModels()
            let names = Set(found.map(\.fileName))
            let missing = WhisperModelCatalog.models.filter { downloads[$0.id] != nil || !names.contains($0.fileName) }
                .sorted { $0.recommended != $1.recommended ? $0.recommended : $0.sizeBytes < $1.sizeBytes }
            count = found.count + missing.count
            let localRows = found.filter {
                SettingsDataTable.matches(query, in: $0.catalogModel?.title ?? "", $0.fileName, $0.path)
            }.map(whisperModelCells)
            let catalogRows = missing.filter {
                SettingsDataTable.matches(query, in: $0.title, $0.fileName, $0.note)
            }.map(whisperDownloadCells)
            rows = localRows + catalogRows
            clearModelsButton.isEnabled = !removableWhisperModels(found).isEmpty
        } else {
            let installed = FluidModel.allCases.filter { FluidModelStore.installed($0) }
            let missing = FluidModel.allCases.filter { !installed.contains($0) }
            count = FluidModel.allCases.count
            let localRows = installed.filter {
                SettingsDataTable.matches(query, in: $0.title, $0.detail, FluidModelStore.directory(for: $0).path)
            }.map(fluidModelCells)
            let catalogRows = missing.filter {
                SettingsDataTable.matches(query, in: $0.title, $0.detail)
            }.map(fluidDownloadCells)
            rows = localRows + catalogRows
            clearModelsButton.isEnabled = !removableFluidModels(installed).isEmpty
        }
        modelGrid.showRows(rows)
        modelGrid.showCount(count, visible: rows.count, empty: "Совпадений не найдено.")
    }

    private func removableWhisperModels(_ found: [WhisperModelFile]) -> [WhisperModelFile] {
        guard let root = ownedModelsDirectory else { return [] }
        return found.filter { model in
            guard model.isManaged, let catalogModel = model.catalogModel, downloads[catalogModel.id] == nil else { return false }
            let file = URL(fileURLWithPath: model.path)
            return file.resolvingSymlinksInPath().path == root.appendingPathComponent(catalogModel.fileName).path
                && (try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])).map {
                    $0.isRegularFile == true && $0.isSymbolicLink != true
                } == true
        }
    }

    private func removableFluidModels(_ installed: [FluidModel]) -> [FluidModel] {
        guard let root = ownedModelsDirectory else { return [] }
        return installed.filter { model in
            let folder = FluidModelStore.directory(for: model)
            return model != downloadingFluidModel
                && folder.resolvingSymlinksInPath().path == root.appendingPathComponent(model.rawValue).path
        }
    }

    private var ownedModelsDirectory: URL? {
        let root = Paths.support.resolvingSymlinksInPath().appendingPathComponent("models", isDirectory: true)
        guard (try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])).map({
            $0.isDirectory == true && $0.isSymbolicLink != true
        }) == true else { return nil }
        return root
    }

    private func knownWhisperModels() -> [WhisperModelFile] {
        var files = WhisperModelStore.foundModels(extraDirectories: modelDirs,
                                                externalPaths: externalModelPaths, excluding: hiddenModelPaths)
        if let active = WhisperModelStore.file(at: selectedModelPath), !hiddenModelPaths.contains(active.path),
           !files.contains(where: { $0.path == active.path }) {
            let resolved = URL(fileURLWithPath: active.path).resolvingSymlinksInPath().path
            if active.isManaged, let index = files.firstIndex(where: {
                $0.isManaged && URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == resolved
            }) {
                files[index] = active
            } else {
                files.insert(active, at: 0)
            }
        }
        return files
    }

    private func modelText(_ name: String, _ detail: String, vocabulary: String? = nil) -> NSView {
        let title = SettingsDataTable.label(name)
        title.font = .systemFont(ofSize: 13, weight: .medium)
        let labels = NSStackView()
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        var fields = [title, SettingsDataTable.label(detail, secondary: true)]
        if let vocabulary { fields.append(SettingsDataTable.label(vocabulary, secondary: true)) }
        for label in fields {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            labels.addArrangedFullWidth(label)
        }
        return SettingsDataTable.padded(labels)
    }

    private func modelControl(_ symbol: String, _ title: String, _ id: String, _ action: Selector) -> NSButton {
        let button = SettingsDataTable.iconButton(symbol, title, target: self, action: action)
        button.identifier = NSUserInterfaceItemIdentifier(id)
        return button
    }

    private func installedActions(path: String, id: String, fluid: Bool) -> NSView {
        let finder = modelControl("folder", "Открыть в Finder", path, #selector(revealModel(_:)))
        var buttons = [finder]
        if fluid {
            let busy = downloadingFluidModel?.rawValue == id
            let button = modelControl(busy ? "xmark.circle" : "checkmark.circle",
                                      busy ? "Отменить проверку" : "Проверить", id, #selector(downloadFluidModel(_:)))
            button.isEnabled = busy || fluidDownload == nil
            buttons.append(button)
        }
        let delete = modelControl("trash", "Удалить модель…", id,
                                  fluid ? #selector(deleteFluidModel(_:)) : #selector(deleteModel(_:)))
        delete.contentTintColor = .systemRed
        delete.isEnabled = !fluid || downloadingFluidModel?.rawValue != id
        buttons.append(delete)
        let actions = NSStackView(views: buttons)
        actions.alignment = .centerY
        actions.spacing = 4
        return SettingsDataTable.padded(actions, layout: .trailing)
    }

    private func whisperModelCells(_ model: WhisperModelFile) -> [NSView] {
        let title = model.catalogModel?.title ?? model.fileName
        let name = model.catalogModel?.experimental == true ? title + " · экспериментальная" : title
        let detail = model.catalogModel?.note ?? "Файл Whisper, добавленный вручную"
        let status = model.isManaged ? "Скачана" : "Добавлена вручную"
        let statusLabel = SettingsDataTable.label(status, secondary: true)
        statusLabel.toolTip = model.path
        return [
            modelText(name, detail, vocabulary: "Словарь: поддерживается"),
            SettingsDataTable.padded(SettingsDataTable.label(model.sizeText, alignment: .right)),
            SettingsDataTable.padded(statusLabel),
            installedActions(path: model.path, id: model.path, fluid: false)
        ]
    }

    private func vocabularyNote(for model: FluidModel) -> String {
        model.supportsVocabulary ? "Словарь: поддерживается" : "Словарь: не используется"
    }

    private func fluidModelCells(_ model: FluidModel) -> [NSView] {
        let busy = downloadingFluidModel == model
        let error = fluidErrors[model]
        let status = modelStatus(busy ? "Проверка: \(Int(fluidDownloadProgress * 100))%" : error ?? "Скачана",
                                 warning: !busy && error != nil, waiting: busy, fraction: fluidDownloadProgress)
        if busy {
            fluidStatuses[model] = status.label
            fluidBars[model] = status.bar
        }
        return [
            modelText(model.title, model.detail, vocabulary: vocabularyNote(for: model)),
            SettingsDataTable.padded(SettingsDataTable.label(model.estimatedSize, alignment: .right)),
            status.cell,
            installedActions(path: FluidModelStore.directory(for: model).path, id: model.rawValue, fluid: true)
        ]
    }

    private func progressBar(_ fraction: Double) -> NSProgressIndicator {
        let bar = NSProgressIndicator()
        bar.style = .bar
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.doubleValue = fraction
        bar.heightAnchor.constraint(equalToConstant: 6).isActive = true
        return bar
    }

    private func modelStatus(_ text: String, warning: Bool = false, waiting: Bool = false,
                             fraction: Double = 0, speed: String? = nil)
        -> (cell: NSView, label: NSTextField, bar: NSProgressIndicator, speed: NSTextField) {
        let label = SettingsDataTable.label(text, secondary: true)
        if warning { label.textColor = .systemOrange }
        let bar = progressBar(fraction)
        let rate = SettingsDataTable.label(speed ?? "", secondary: true)
        let views: [NSView] = waiting ? [label, bar] + (speed == nil ? [] : [rate]) : [label]
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        if waiting { bar.widthAnchor.constraint(equalToConstant: 106).isActive = true }
        return (SettingsDataTable.padded(stack), label, bar, rate)
    }

    private func downloadControl(_ id: String, busy: Bool, retry: Bool, action: Selector) -> NSButton {
        let title = busy ? "Отменить загрузку" : retry ? "Повторить загрузку" : "Скачать"
        let symbol = busy ? "xmark.circle" : retry ? "arrow.clockwise" : "arrow.down.to.line"
        return modelControl(symbol, title, id, action)
    }

    private func whisperDownloadCells(_ model: WhisperModel) -> [NSView] {
        let id = model.id
        let busy = downloads[id] != nil
        let fraction = downloadProgress[id] ?? 0
        let free = ((try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()))?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        let noSpace = free < model.sizeBytes + 200 * 1024 * 1024
        let error = downloadErrors[id]
        let status = modelStatus(busy ? "Загрузка: \(Int(fraction * 100))%" :
            noSpace ? "Недостаточно места" : error ?? "Не скачана",
            warning: !busy && (error != nil || noSpace), waiting: busy, fraction: fraction,
            speed: busy ? speedText(downloadSpeeds[id] ?? 0, model: model, progress: fraction) : nil)
        if busy {
            downloadBars[id] = status.bar
            downloadPercents[id] = status.label
            downloadSpeedLabels[id] = status.speed
        }
        let button = downloadControl(id, busy: busy, retry: error != nil, action: #selector(downloadModel(_:)))
        button.isEnabled = busy || !noSpace
        if noSpace && !busy { button.toolTip = "Для загрузки нужно \(model.sizeText) плюс запас 200 МБ." }
        let title = model.experimental ? model.title + " · экспериментальная" : model.title
        return [modelText(title, model.note, vocabulary: "Словарь: поддерживается"), SettingsDataTable.padded(SettingsDataTable.label(model.sizeText, alignment: .right)),
                status.cell, SettingsDataTable.padded(button, layout: .trailing)]
    }

    private func fluidDownloadCells(_ model: FluidModel) -> [NSView] {
        let busy = downloadingFluidModel == model
        let error = fluidErrors[model]
        let status = modelStatus(busy ? "Загрузка: \(Int(fluidDownloadProgress * 100))%" : error ?? "Не скачана",
                                 warning: error != nil, waiting: busy, fraction: fluidDownloadProgress)
        if busy {
            fluidStatuses[model] = status.label
            fluidBars[model] = status.bar
        }
        let button = downloadControl(model.rawValue, busy: busy, retry: error != nil, action: #selector(downloadFluidModel(_:)))
        button.isEnabled = fluidDownload == nil || busy
        return [modelText(model.title, model.detail, vocabulary: vocabularyNote(for: model)),
                SettingsDataTable.padded(SettingsDataTable.label(model.estimatedSize, alignment: .right)),
                status.cell, SettingsDataTable.padded(button, layout: .trailing)]
    }

    @objc private func openModelsFolder() {
        NSWorkspace.shared.open(WhisperModelStore.modelsDirectory)
    }

    private func speedText(_ speed: Double, model: WhisperModel, progress: Double) -> String {
        guard speed > 0 else { return "Загрузка…" }
        let written = Double(model.sizeBytes) * progress
        let remaining = max(0, Double(model.sizeBytes) - written)
        let seconds = remaining / speed
        let eta: String
        if seconds < 60 {
            eta = "\(max(1, Int(seconds.rounded()))) с"
        } else {
            eta = "\(max(1, Int((seconds / 60).rounded()))) мин"
        }
        return "\(WhisperSize.text(Int64(speed)))/с · осталось \(eta)"
    }

    @objc private func downloadModel(_ sender: NSButton) {
        guard !UpdateCoordinator.shared.isInstalling else { return }
        guard selectedTechnology == .whisper,
              let id = sender.identifier?.rawValue,
              let model = WhisperModelCatalog.models.first(where: { $0.id == id }) else { return }

        if let active = downloads[id] {
            active.cancel()
            downloads[id] = nil
            downloadProgress[id] = nil
            refreshModels()
            return
        }

        let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
        let free = (attrs?[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
        if free < model.sizeBytes + 200 * 1024 * 1024 {
            let alert = NSAlert()
            alert.messageText = "Недостаточно места"
            alert.informativeText = "Для загрузки нужно \(model.sizeText) плюс запас 200 МБ."
            alert.runModal()
            return
        }

        let downloader = ModelDownloader(model: model)
        downloads[id] = downloader
        downloadErrors[id] = nil
        downloadProgress[id] = 0

        downloader.onProgress = { [weak self, weak downloader] value, speed in
            guard let self, let downloader, self.downloads[id] === downloader else { return }
            self.downloadProgress[id] = value
            self.downloadSpeeds[id] = speed
            self.downloadBars[id]?.doubleValue = value
            self.downloadPercents[id]?.stringValue = "Загрузка: \(Int(value * 100))%"
            self.downloadPercents[id]?.isHidden = false
            self.downloadSpeedLabels[id]?.stringValue = self.speedText(speed, model: model, progress: value)
            self.downloadSpeedLabels[id]?.isHidden = false
        }
        downloader.onFinish = { [weak self, weak downloader] result in
            guard let self, let downloader, self.downloads[id] === downloader else { return }
            self.downloads[id] = nil
            self.downloadProgress[id] = nil
            self.downloadSpeeds[id] = nil
            switch result {
            case .success(let url):
                self.refreshModels()
                Log.write("model: скачана \(url.lastPathComponent)")
            case .failure(let error):
                self.downloadErrors[id] = "Не удалось скачать"
                self.refreshModels()
                Log.write("model: ошибка загрузки \(model.id): \(error.localizedDescription)")
                let alert = NSAlert()
                alert.messageText = "Не удалось скачать модель"
                alert.informativeText = error.localizedDescription
                alert.runModal()
            }
        }
        downloader.start()
        refreshModels()
    }

    @objc private func revealModel(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func modelRemovalAllowed() -> Bool {
        guard !debugIsBusy, !isCapturingDiscord(), !RecordingResults.shared.usesModels, !UpdateCoordinator.shared.isInstalling else {
            let alert = NSAlert()
            alert.messageText = "Модель сейчас может использоваться"
            alert.informativeText = "Дождитесь завершения распознавания или обновления и повторите."
            alert.runModal()
            return false
        }
        return true
    }

    @objc private func clearDownloadedModels() {
        let engine = selectedTechnology
        let whisper = engine == .whisper ? removableWhisperModels(knownWhisperModels()) : []
        let fluid = engine == .fluidAudio
            ? removableFluidModels(FluidModel.allCases.filter { FluidModelStore.installed($0) }) : []
        guard !whisper.isEmpty || !fluid.isEmpty else { return }
        guard modelRemovalAllowed() else { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Удалить скачанные модели?"
        let name = engine == .whisper ? "Whisper" : "FluidAudio"
        alert.informativeText = "Скачанные модели \(name) будут удалены из хранилища TableScribe, включая скрытые поиском. Внешние файлы останутся в списке и на диске."
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: "Удалить").hasDestructiveAction = true
        guard alert.runModal() == .alertSecondButtonReturn,
              engine == selectedTechnology, modelRemovalAllowed() else { return }

        var failures: [String] = []
        var removed = false
        for model in removableWhisperModels(whisper) {
            guard WhisperModelStore.file(at: model.path)?.isManaged == true else { continue }
            do {
                try FileManager.default.removeItem(atPath: model.path)
                externalModelPaths.removeAll { $0 == model.path }
                if !selectedModelPath.isEmpty,
                   URL(fileURLWithPath: selectedModelPath).standardizedFileURL.path == model.path {
                    selectedModelPath = ""
                }
                removed = true
            } catch {
                failures.append("\(model.fileName) — \(error.localizedDescription)")
            }
        }
        for model in removableFluidModels(fluid) where FluidModelStore.installed(model) {
            do {
                try FluidModelStore.removeInstalled(model)
                fluidErrors[model] = nil
                removed = true
            } catch {
                failures.append("\(model.title) — \(error.localizedDescription)")
            }
        }
        refreshModels()
        updateDirtyState()
        if removed { onModelRemoved?() }
        if !failures.isEmpty {
            let error = NSAlert()
            error.messageText = "Не удалось удалить модели"
            error.informativeText = failures.joined(separator: "\n")
            error.runModal()
        }
    }

    @objc private func deleteModel(_ sender: NSButton) {
        guard selectedTechnology == .whisper, let path = sender.identifier?.rawValue,
              let model = WhisperModelStore.file(at: path), modelRemovalAllowed() else { return }
        if !model.isManaged {
            let alert = NSAlert()
            alert.messageText = "Удалить «\(model.fileName)»?"
            alert.informativeText = "При удалении из приложения файл останется на диске.\n\n\(model.path)"
            alert.addButton(withTitle: "Отмена")
            alert.addButton(withTitle: "Удалить из приложения")
            alert.addButton(withTitle: "Удалить с диска…")
            switch alert.runModal() {
            case .alertSecondButtonReturn:
                forgetWhisperModel(path, excludeFile: true)
                return
            case .alertThirdButtonReturn: break
            default: return
            }
        }
        let detail = "Файл модели будет удалён с диска. Это действие нельзя отменить.\n\n" + model.path
        guard confirmDiskRemoval(model.fileName, detail: detail),
              modelRemovalAllowed() else { return }
        do {
            guard WhisperModelStore.file(at: path) != nil else { throw CocoaError(.fileNoSuchFile) }
            try FileManager.default.removeItem(atPath: path)
            forgetWhisperModel(path, excludeFile: false)
            onModelRemoved?()
        } catch { reportModelRemoval(error) }
    }

    @objc private func deleteFluidModel(_ sender: NSButton) {
        guard selectedTechnology == .fluidAudio, let id = sender.identifier?.rawValue,
              let model = FluidModel(rawValue: id), FluidModelStore.installed(model),
              downloadingFluidModel != model, modelRemovalAllowed(),
              confirmDiskRemoval(model.title, detail: "Папка модели будет удалена с диска. Это действие нельзя отменить."),
              downloadingFluidModel != model, modelRemovalAllowed() else { return }
        do {
            try FluidModelStore.removeInstalled(model)
            fluidErrors[model] = nil
            refreshModels()
            onModelRemoved?()
        } catch { reportModelRemoval(error) }
    }

    private func forgetWhisperModel(_ path: String, excludeFile: Bool) {
        externalModelPaths.removeAll { $0 == path }
        if excludeFile, !hiddenModelPaths.contains(path) { hiddenModelPaths.append(path) }
        if selectedModelPath == path { selectedModelPath = "" }
        refreshModels()
        updateDirtyState()
    }

    private func confirmDiskRemoval(_ name: String, detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Удалить «\(name)» с диска?"
        alert.informativeText = detail
        alert.addButton(withTitle: "Отмена")
        let remove = alert.addButton(withTitle: "Удалить с диска")
        remove.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func reportModelRemoval(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = "Не удалось удалить модель"
        alert.informativeText = error.localizedDescription
        alert.runModal()
        refreshModels()
    }

    @objc private func addModelFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "bin") ?? .data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard WhisperModelStore.isWhisperModel(at: url) else {
            let alert = NSAlert()
            alert.messageText = "Это не модель Whisper"
            alert.informativeText = "Нужен файл ggml-*.bin от whisper.cpp."
            alert.runModal()
            return
        }
        let path = url.standardized.path
        if !WhisperModelStore.isManaged(path: path), !externalModelPaths.contains(path) { externalModelPaths.append(path) }
        hiddenModelPaths.removeAll { $0 == path }
        selectedModelPath = path
        recognitionValidationMessage = ""
        refreshModels()
    }

    func showDebugWindow() {
        if debugWindow == nil {
            debugWindow = DebugWindow(microphone: {
                let settings = SettingsStore.load()
                let device = AudioInputDevice.resolve(name: settings.microphone, uid: settings.microphoneUID)
                    ?? AudioInputDevice.resolve(name: "")
                return (device?.name ?? "", device?.uid ?? "")
            })
        }
        debugWindow?.show()
    }

    private func refreshLaunchStatus() {
        let status = SMAppService.mainApp.status
        loadedLaunchAtLogin = status == .enabled
        launchCheck.state = loadedLaunchAtLogin ? .on : .off
        if status == .requiresApproval {
            launchNote.stringValue = "Подтвердите в System Settings → Login Items"
            launchNote.isHidden = false
        } else {
            launchNote.stringValue = ""
            launchNote.isHidden = true
        }
    }

    @objc private func changeRecognitionTechnology() {
        let index = max(0, technologyPopup.indexOfSelectedItem)
        let technology = RecognitionTechnology.allCases[index]
        guard technology.isSupported else { return }
        selectedTechnology = technology
        modelSearch.stringValue = ""
        recognitionValidationMessage = ""
        refreshModels()
    }

    @objc private func changeRecognitionModel() {
        guard let id = modelPopup.selectedItem?.representedObject as? String else { return }
        switch selectedTechnology {
        case .whisper:
            guard WhisperModelStore.file(at: id) != nil else { refreshModels(); return }
            selectedModelPath = id
        case .fluidAudio:
            guard let model = FluidModel(rawValue: id), FluidModelStore.installed(model) else { refreshModels(); return }
            selectedFluidModel = model
        }
        recognitionValidationMessage = ""
        refreshModels()
        updateDirtyState()
    }

    @objc private func toggleVocabulary() {
        useVocabulary = vocabularySwitch.state == .on
        vocabularyEditor.updateUsage(useVocabulary)
        updateDirtyState()
    }

    @objc private func downloadFluidModel(_ sender: NSButton) {
        guard !UpdateCoordinator.shared.isInstalling else { return }
        guard selectedTechnology == .fluidAudio, FluidModelStore.supported,
              let raw = sender.identifier?.rawValue, let model = FluidModel(rawValue: raw) else { return }
        if let download = fluidDownload {
            guard downloadingFluidModel == model else { return }
            download.stop()
            fluidDownload = nil
            downloadingFluidModel = nil
            refreshModels()
            return
        }
        let download = ASRProcess(directory: FluidModelStore.directory(for: model))
        fluidDownload = download
        downloadingFluidModel = model
        fluidDownloadProgress = 0
        fluidErrors[model] = nil
        var completed = false
        download.onEvent = { [weak self, weak download] event in
            guard let self, let download, self.fluidDownload === download else { return }
            switch event["event"] as? String {
            case "progress":
                self.fluidDownloadProgress = max(0, min(1, event["progress"] as? Double ?? 0))
                let verb = FluidModelStore.installed(model) ? "Проверка" : "Загрузка"
                self.fluidStatuses[model]?.stringValue = "\(verb): \(Int(self.fluidDownloadProgress * 100))%"
                self.fluidBars[model]?.doubleValue = self.fluidDownloadProgress
            case "installed":
                completed = true
                self.fluidDownload = nil
                self.downloadingFluidModel = nil
                self.refreshModels()
            case "error":
                completed = true
                self.fluidDownload = nil
                self.downloadingFluidModel = nil
                self.fluidErrors[model] = "Не удалось загрузить или проверить модель. Повторите попытку"
                self.refreshModels()
            default: break
            }
        }
        download.onExit = { [weak self, weak download] in
            guard let self, let download, self.fluidDownload === download, !completed else { return }
            self.fluidDownload = nil
            self.downloadingFluidModel = nil
            self.fluidErrors[model] = "Загрузка прервана. Можно повторить"
            self.refreshModels()
        }
        do { try download.start(mode: "download", model: model) }
        catch {
            fluidDownload = nil
            downloadingFluidModel = nil
            fluidErrors[model] = "Не удалось запустить загрузку: \(error.localizedDescription)"
            refreshModels()
            return
        }
        refreshModels()
    }

    private var parsedBatchSize: Int? {
        guard let value = Int(batchSize.stringValue.trimmingCharacters(in: .whitespaces)), value > 0 else { return nil }
        return value
    }

    private func currentSettings() -> Settings {
        var settings = providerSettingsDraft
        settings.archiveProviderSelection.id = settings.archiveProvider?.id
        settings.language = languages[max(0, languagePopup.indexOfSelectedItem)]
        settings.historyArchiveFolder = archiveFolder?.path
        settings.markdownOptions = .init(includePlayer: archivePlayer.state == .on,
                                         includeSummary: archiveSummary.state == .on,
                                         classifySpeech: archiveSplit.state == .on,
                                         includeOriginal: archiveOriginal.state == .on,
                                         batchSize: parsedBatchSize ?? loadedSettings.markdownOptions.batchSize,
                                         keepBeforeAI: archiveBeforeAI.state == .on,
                                         campaignOverview: campaignOverview.state == .on)
        settings.whisperModelPath = selectedModelPath
        settings.whisperModelDirs = modelDirs
        settings.whisperExternalModelPaths = externalModelPaths
        settings.hiddenModelPaths = hiddenModelPaths
        settings.recognitionTechnology = selectedTechnology
        settings.fluidModel = selectedFluidModel
        settings.speechVocabulary = vocabularyEditor.terms
        settings.useSpeechVocabulary = useVocabulary
        return settings
    }

    private func hasUnsavedChanges() -> Bool {
        currentSettings() != loadedSettings
            || (launchCheck.state == .on) != loadedLaunchAtLogin
            || providerKeys != loadedProviderKeys
            || vocabularyEditor.hasChanges
    }

    private func loadValues() {
        let settings = SettingsStore.load()
        selectedTechnology = settings.recognitionTechnology.isSupported ? settings.recognitionTechnology : .whisper
        selectedFluidModel = settings.fluidModel
        recognitionValidationMessage = ""
        vocabularyEditor.load(settings.speechVocabulary)
        useVocabulary = settings.useSpeechVocabulary

        languagePopup.selectItem(at: languages.firstIndex(of: settings.language) ?? 0)

        providers = settings.providers
        archiveProviderID = settings.archiveProviderSelection.id
        chronicleSelection = settings.chronicleSelection
        providerKeys = [:]
        for provider in providers {
            providerKeys[provider.id] = provider.kind.usesAPIKey
                ? (Keychain.value(for: provider.keychainAccount) ?? "")
                : ""
        }
        loadedProviderKeys = providerKeys

        refreshLaunchStatus()

        modelDirs = settings.whisperModelDirs
        externalModelPaths = settings.whisperExternalModelPaths
        hiddenModelPaths = settings.hiddenModelPaths
        selectedModelPath = settings.whisperModelPath
        if selectedModelPath.isEmpty,
           let auto = WhisperModelStore.activeModel(settings: settings) {
            selectedModelPath = auto.path
        }
        refreshModels()

        archiveFolder = settings.historyArchiveFolder.flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
        }
        loadPartyAnalysisOptions(settings.markdownOptions)
        refreshProviderMenus()
        refreshProvidersList()

        loadedSettings = settings
        refreshChronicleStatus()
        refreshArchiveFolder()
        loadedSettings.whisperModelPath = selectedModelPath
        loadedSettings.recognitionTechnology = selectedTechnology
        loadedSettings.fluidModel = selectedFluidModel
        updateDirtyState()
    }

    @objc private func resetDefaults() {
        let tabName = pageMeta(currentTab).title
        let confirm = NSAlert()
        confirm.messageText = "Сбросить раздел «\(tabName)»?"
        confirm.informativeText = "Несохранённые изменения в этом разделе будут заменены значениями по умолчанию."
        confirm.addButton(withTitle: "Сбросить")
        confirm.addButton(withTitle: "Отмена")
        guard confirm.runModal() == .alertFirstButtonReturn else { return }

        switch currentTab {
        case "providers":
            let provider = AIProvider.openCodeDefault()
            providers = [provider]
            providerKeys = [provider.id: ""]
            archiveProviderID = nil
            chronicleSelection = .session
            refreshProvidersList()
            refreshProviderMenus()
        case "models":
            selectedTechnology = .whisper
            selectedFluidModel = .nemotron
            useVocabulary = Settings().useSpeechVocabulary
            recognitionValidationMessage = ""
            languagePopup.selectItem(at: 0)
            modelDirs = []
            externalModelPaths = []
            hiddenModelPaths = []
            selectedModelPath = WhisperModelStore.autoSelect(
                from: WhisperModelStore.foundModels())?.path ?? ""
            refreshModels()
        case "campaign-analysis":
            campaignOverview.state = .off
        case "party-analysis":
            archiveProviderID = nil
            chronicleSelection = .session
            loadPartyAnalysisOptions(.init())
            refreshProviderMenus()
            refreshProvidersList()
        default:
            return
        }
        updateDirtyState()
    }

    @objc private func cancel() {
        window?.performClose(nil)
    }

    @objc private func saveSettings() {
        guard !batchSize.isEnabled || parsedBatchSize != nil else {
            selectTab("party-analysis")
            showMarkdownMessage("Введите целое число реплик в пакете. Минимум — 1.")
            return
        }
        let settings = currentSettings()
        let changedTechnology = settings.recognitionTechnology != loadedSettings.recognitionTechnology
        let changedWhisper = settings.whisperModelPath != loadedSettings.whisperModelPath
        let changedFluid = settings.fluidModel != loadedSettings.fluidModel
        if settings.recognitionTechnology == .fluidAudio, (changedTechnology || changedFluid),
           !FluidModelStore.installed(settings.fluidModel) {
            recognitionValidationMessage = "Сначала скачайте и проверьте выбранную модель FluidAudio."
        } else if ((settings.recognitionTechnology == .whisper && changedTechnology)
                    || (changedWhisper && !settings.whisperModelPath.isEmpty)),
                  WhisperModelStore.activeModel(settings: settings) == nil {
            recognitionValidationMessage = "Сначала скачайте и выберите доступную модель Whisper."
        } else { recognitionValidationMessage = "" }
        if !recognitionValidationMessage.isEmpty {
            selectTab("models")
            refreshModels()
            return
        }


        if let error = validateProviders() {
            let alert = NSAlert()
            alert.messageText = "Проверьте провайдеров"
            alert.informativeText = error
            alert.runModal()
            selectTab("providers")
            return
        }

        let wantLaunch = launchCheck.state == .on
        if wantLaunch, SMAppService.mainApp.status != .enabled {
            do { try SMAppService.mainApp.register() }
            catch { Log.write("login item: register failed: \(error.localizedDescription)") }
        } else if !wantLaunch,
                  SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval {
            do { try SMAppService.mainApp.unregister() }
            catch { Log.write("login item: unregister failed: \(error.localizedDescription)") }
        }
        Log.write("login item: requested=\(wantLaunch) status=\(SMAppService.mainApp.status.rawValue)")

        var normalizedKeys: [UUID: String] = [:]
        for provider in settings.providers {
            let key = provider.kind.usesAPIKey
                ? (providerKeys[provider.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            normalizedKeys[provider.id] = key
            if provider.kind.usesAPIKey, !key.isEmpty {
                Keychain.set(key, for: provider.keychainAccount)
            } else {
                Keychain.delete(account: provider.keychainAccount)
            }
        }
        let currentIDs = Set(settings.providers.map(\.id))
        for old in loadedSettings.providers where !currentIDs.contains(old.id) {
            Keychain.delete(account: old.keychainAccount)
        }
        providerKeys = normalizedKeys

        guard SettingsStore.save(settings) else {
            if let window {
                let alert = NSAlert()
                alert.messageText = "Не удалось сохранить настройки."
                alert.beginSheetModal(for: window)
            }
            return
        }
        let searchKeyChanged = settings.chronicleProvider.map { normalizedKeys[$0.id] != loadedProviderKeys[$0.id] } ?? false
        let keyChanged = settings.archiveProvider.map { normalizedKeys[$0.id] != loadedProviderKeys[$0.id] } ?? false
        loadedSettings = settings
        refreshChronicleStatus()
        refreshArchiveFolder()
        loadedProviderKeys = normalizedKeys
        aiConnection.check(settings.archiveProvider, force: keyChanged)
        chronicleConnection.configure(settings.chronicleProvider, force: searchKeyChanged)
        loadedLaunchAtLogin = SMAppService.mainApp.status == .enabled
        onSettingsSaved?()
        Log.write("settings saved providers=\(settings.providers.count)")
        allowClose = true
        window?.close()
        allowClose = false
    }

    private func validateProviders() -> String? {
        var names = Set<String>()
        for provider in providers {
            let name = provider.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let model = provider.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return "Укажите название каждого провайдера." }
            let normalized = name.lowercased()
            guard names.insert(normalized).inserted else {
                return "Названия провайдеров не должны совпадать: «\(name)»."
            }
            guard !model.isEmpty else { return "Укажите модель для «\(name)»." }
            switch provider.kind {
            case .chatgpt:
                guard !provider.providerID.isEmpty else { return "Подключите аккаунт ChatGPT для «\(name)»." }
            case .opencode:
                guard !provider.providerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return "Укажите provider ID OpenCode для «\(name)»."
                }
            case .openai, .anthropic:
                let base = provider.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !base.isEmpty else {
                    return "Укажите базовый URL для «\(name)»."
                }
                do {
                    _ = try AIProviderURL.validateBase(base)
                } catch {
                    return "Провайдер «\(name)»: \(error.localizedDescription)"
                }
            }
        }
        return nil
    }
}

/// Документ NSScrollView с началом координат сверху — иначе контент
/// прижимается к нижнему краю окна.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

extension SettingsWindow: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        if field === batchSize { updateDirtyState() }
        if field === providerSearch { refreshProvidersList() }
        if field === modelSearch { renderModelRows() }
    }
}
