import AppKit

@main
enum EntryPoint {
    @MainActor static func main() {
        let app = NSApplication.shared
        let controller = TableScribeController()
        TextEditingCommands.install(in: app)
        app.delegate = controller
        app.setActivationPolicy(.regular)
        withExtendedLifetime(controller) { app.run() }
    }
}

@MainActor
final class TableScribeController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
    private let discordConnection = DiscordBotConnection()
    private let aiConnection = AIProviderConnection()
    private lazy var chronicleConnection = ChronicleConnection(session: aiConnection)
    private lazy var settings = SettingsWindow(discordConnection: discordConnection, aiConnection: aiConnection,
                                               chronicleConnection: chronicleConnection)
    private var item: NSStatusItem!
    private let statusMenu = NSMenu()
    private var launcherClickMonitor: Any?
    private var launcherPressActive = false
    private var menuScreen: NSScreen?
    private var updateItem: NSMenuItem!
    private let updates = UpdateCoordinator.shared
    private lazy var updatePanel = UpdatePanelWindow(updates: updates)
    private lazy var partyLauncher = PartyLauncherWindow(
        discordConnection: discordConnection, aiConnection: aiConnection, chronicleConnection: chronicleConnection,
        openSettings: { [weak self] in self?.showSettings() },
        openDiscordSettings: { [weak self] in self?.showDiscordSettings() },
        openAISettings: { [weak self] in self?.showAISettings() },
        openChronicleSettings: { [weak self] in
            let hasProfiles = SettingsStore.loadSaved()?.providers.isEmpty == false
            self?.settings.selectTab(hasProfiles ? "party-analysis" : "providers")
            self?.showSettings()
        },
        openArchiveSettings: { [weak self] in
            self?.settings.selectTab("general")
            self?.showSettings()
        },
        languageChanged: { [weak self] language in self?.settings.applySavedLanguage(language) }
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = MenuBarIcon.image
        item.button?.setAccessibilityLabel("TableScribe")
        let menu = statusMenu
        menu.delegate = self
        _ = add("TableScribe", #selector(openLauncherFromMenu), to: menu)
        _ = add("Настройки…", #selector(showSettings), to: menu)
        menu.addItem(.separator())
        updateItem = add("Проверить обновления", #selector(checkUpdates), to: menu)
        _ = add("Выйти из TableScribe", #selector(quit), to: menu)
        item.menu = menu
        launcherClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
            guard let self else { return event }
            if event.type == .leftMouseUp {
                if launcherPressActive {
                    endLauncherPress()
                    return nil
                }
                return event
            }
            guard let button = item.button, let window = button.window,
                  event.window === window,
                  button.bounds.contains(button.convert(event.locationInWindow, from: nil)),
                  event.modifierFlags.intersection([.control, .command]).isEmpty else { return event }
            let screen = screenAtStatusClick()
            launcherPressActive = true
            button.highlight(true)
            button.displayIfNeeded()
            showPartyLauncher(on: screen, fromStatusItem: true)
            return nil
        }
        settings.onSettingsSaved = { [weak self] in
            self?.partyLauncher.refreshRecognition()
        }
        settings.isCapturingDiscord = { [weak self] in self?.partyLauncher.isRecordingDiscord == true }
        updates.isBusy = { [weak self] in
            guard let self else { return false }
            return settings.hasActiveOperations || partyLauncher.isRecordingDiscord || RecordingResults.shared.usesModels
                || HistoryStore.shared.hasPendingArchiveJobs || SessionAnalysisCoordinator.shared.hasRunningJobs
        }
        NotificationCenter.default.addObserver(self, selector: #selector(updatesDidChange(_:)),
                                               name: UpdateCoordinator.didChange, object: updates)
        #if canImport(Sparkle)
        updates.start(backend: SparkleUpdateBackend())
        #endif
        updates.checkAutomatically()
        showPartyLauncher()
        checkConnectionsAtLaunch()
        RecordingResults.shared.restoreLatest()
    }

    private func add(_ title: String, _ action: Selector, to menu: NSMenu) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
        entry.target = self
        menu.addItem(entry)
        return entry
    }

    func menuWillOpen(_ menu: NSMenu) {
        endLauncherPress()
        menuScreen = screenAtStatusClick()
        refreshUpdateMenu()
    }

    private func screenAtStatusClick() -> NSScreen? {
        // На нескольких дисплеях macOS показывает копии одного и того же значка.
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(point) } ?? item.button?.window?.screen
    }

    private func endLauncherPress() {
        guard launcherPressActive else { return }
        launcherPressActive = false
        item.button?.highlight(false)
    }

    func applicationDidResignActive(_ notification: Notification) {
        endLauncherPress()
    }

    @objc private func checkUpdates() { updates.checkManually(fromMenu: true) }

    @objc private func updatesDidChange(_ notification: Notification) {
        refreshUpdateMenu()
        settings.refreshUpdates()
        updatePanel.refresh()
    }

    private func refreshUpdateMenu() {
        updateItem.title = updates.phase == .checking ? "Проверяю обновления…" : "Проверить обновления"
        updateItem.isEnabled = updates.canCheck
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem === updateItem { return updates.canCheck }
        return true
    }

    @objc private func openLauncherFromMenu() {
        let screen = NSScreen.screens.first { $0 == menuScreen } ?? screenAtStatusClick()
        showPartyLauncher(on: screen, fromStatusItem: true)
    }

    private func showPartyLauncher(on screen: NSScreen? = nil, fromStatusItem: Bool = false) {
        partyLauncher.open(on: screen, fromStatusItem: fromStatusItem)
        updates.checkAutomatically()
    }

    @objc private func showSettings() {
        if settings.window?.isVisible == true {
            settings.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else { settings.show() }
    }

    private func showDiscordSettings() {
        settings.selectTab("discord")
        showSettings()
    }

    private func showAISettings() {
        settings.selectTab("providers")
        showSettings()
    }

    private func checkConnectionsAtLaunch() {
        Task { [weak self] in
            guard let self else { return }
            // До первого сохранения Settings() содержит демонстрационный профиль OpenCode.
            let saved = SettingsStore.loadSaved()
            let profile = saved?.archiveProvider
            aiConnection.check(profile)
            chronicleConnection.configure(saved?.chronicleProvider)
            let target = await StartupSettingsTarget.check(discord: discordConnection, ai: aiConnection,
                                                           profile: profile, waitForNotice: partyLauncher.waitForConnectionNotice)
            switch target {
            case .discord: showDiscordSettings()
            case .providers: showAISettings()
            case nil: break
            }
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPartyLauncher()
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if partyLauncher.isRecordingDiscord {
            partyLauncher.stopDiscordRecording()
            showPartyLauncher()
            return .terminateCancel
        }
        if RecordingResults.shared.usesModels {
            showPartyLauncher()
            return .terminateCancel
        }
        let hasArchives = HistoryStore.shared.finishPendingArchive {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return hasArchives ? .terminateLater : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let launcherClickMonitor { NSEvent.removeMonitor(launcherClickMonitor) }
        NotificationCenter.default.removeObserver(self)
        OpenCodeProvider.stop()
    }
}
