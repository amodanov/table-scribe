import AppKit
import Combine
import SwiftUI

@MainActor
final class PartyLauncherWindow: NSWindowController, NSWindowDelegate {
    private let state: PartyLauncherState
    private var campaignsObserver: NSObjectProtocol?

    init(discordConnection: DiscordBotConnection, aiConnection: AIProviderConnection, chronicleConnection: ChronicleConnection,
         openSettings: @escaping () -> Void,
         openDiscordSettings: @escaping () -> Void, openAISettings: @escaping () -> Void,
         openChronicleSettings: @escaping () -> Void, openArchiveSettings: @escaping () -> Void = {},
         languageChanged: @escaping (String) -> Void) {
        let state = PartyLauncherState(connection: discordConnection, aiConnection: aiConnection,
                                       languageChanged: languageChanged)
        self.state = state
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 840, height: 660),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        super.init(window: window)
        state.window = window
        campaignsObserver = NotificationCenter.default.addObserver(
            forName: CampaignCatalog.didChange, object: nil, queue: .main
        ) { [weak state] _ in
            MainActor.assumeIsolated { state?.reloadCampaigns() }
        }
        window.delegate = self
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(updateScenePlayback),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil
        )
        window.title = "TableScribe — Компания"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = NSHostingView(rootView: PartyLauncherView(
            state: state, discord: state.discord, connection: discordConnection,
            chronicle: state.chronicle, chronicleConnection: chronicleConnection,
            openSettings: openSettings, openDiscordSettings: openDiscordSettings, openAISettings: openAISettings,
            openChronicleSettings: openChronicleSettings, openArchiveSettings: openArchiveSettings))
        window.contentMinSize = NSSize(width: 440, height: 660)
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit {
        if let campaignsObserver { NotificationCenter.default.removeObserver(campaignsObserver) }
    }

    func open(on screen: NSScreen? = nil, fromStatusItem: Bool = false) {
        guard let window else { return }
        state.reloadCampaigns()
        refreshRecognition()
        if let screen, screen != window.screen {
            let area = screen.visibleFrame
            let minimum = window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).size
            let width = max(minimum.width, min(window.frame.width, area.width))
            let height = max(minimum.height, min(window.frame.height, area.height))
            let frame = NSRect(x: max(area.minX, (area.midX - width / 2).rounded()),
                               y: min(area.maxY - height, (area.midY - height / 2).rounded()),
                               width: width, height: height)
            window.setFrame(frame, display: false)
        }
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        if fromStatusItem && !NSApp.isActive {
            // Клик по значку явно запрашивает окно, даже если другое приложение ещё активно.
            window.orderFrontRegardless()
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.addsToRecentItems = false
            configuration.allowsRunningApplicationSubstitution = false
            NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
        }
        updateScenePlayback()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateScenePlayback()
    }

    func windowWillClose(_ notification: Notification) {
        state.sceneClock.setRunning(false)
        UpdateCoordinator.shared.launcherClosed()
    }

    @objc private func updateScenePlayback() {
        let visible = window?.occlusionState.contains(.visible) == true
        state.sceneClock.setRunning(visible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func refreshRecognition() { state.refreshRecognition() }
    func waitForConnectionNotice() async { await state.noticeTask?.value }
    var isRecordingDiscord: Bool { state.discord.isCapturing }
    func stopDiscordRecording() { state.discord.stop() }
}

@MainActor
private final class PartyLauncherState: ObservableObject {
    static let languages = [("ru", "Русский"), ("en", "English"), ("auto", "Авто")]

    private let languageChanged: (String) -> Void
    private let connection: DiscordBotConnection
    private var channelUpdates: AnyCancellable?
    private var connectionUpdates: AnyCancellable?
    private(set) var noticeTask: Task<Void, Never>?
    private var noticeReadyAt = ContinuousClock.now
    @Published private(set) var visibleNotice: ConnectionNotice?
    @Published private(set) var reservedNoticeHeight: CGFloat = 0
    let discord = DiscordRecording()
    let chronicle = ChroniclerState()
    private var addedPanelWidth: CGFloat = 0
    weak var window: NSWindow?

    @Published private(set) var saved = CampaignCatalog.load()
    @Published private(set) var technology: RecognitionTechnology = .whisper
    @Published private(set) var modelName: String?
    @Published private(set) var language = "ru"
    @Published var sceneClock = TavernVisibleClock()
    @Published var name = "" { didSet { feedback = nil } }
    @Published var chosenChannelID: String? { didSet { feedback = nil } }
    @Published private(set) var channels = DiscordChannelList([])
    var channel: DiscordChannelList.Selection? {
        channels.selection(preferredID: chosenChannelID ?? selected?.lastDiscordChannelID)
    }
    @Published private(set) var creating = false
    @Published private(set) var feedback: String?

    init(connection: DiscordBotConnection, aiConnection: AIProviderConnection,
         languageChanged: @escaping (String) -> Void) {
        self.connection = connection
        self.languageChanged = languageChanged
        channelUpdates = connection.$status.sink { [weak self] in self?.updateChannels($0) }
        connectionUpdates = ConnectionNotice.updates(discord: connection, ai: aiConnection)
            .sink { [weak self] notice in self?.presentNotice(notice) }
    }

    private func updateChannels(_ status: DiscordBotConnection.Status) {
        guard case .connected(_, .available(let servers)) = status else {
            channels = DiscordChannelList([])
            return
        }
        channels = DiscordChannelList(servers)
        if let id = chosenChannelID, channels.selection(preferredID: id)?.channel.id != id {
            chosenChannelID = nil
        }
    }

    private func presentNotice(_ notice: ConnectionNotice) {
        noticeTask?.cancel()
        // Оба старта из одного прохода главного потока попадают в первый кадр вместе.
        noticeTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.sleep(until: noticeReadyAt, clock: .continuous)
                try Task.checkCancellation()
                if !notice.rows.isEmpty {
                    reservedNoticeHeight = notice.rows.count == 1 ? 46 : 76
                    if visibleNotice == nil { showNotice(notice) }
                    else { visibleNotice = notice }
                    guard let lifetime = notice.lifetime else { return }
                    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                    try await Task.sleep(for: lifetime - (reduceMotion ? .zero : ConnectionNotice.exitDuration))
                }
                if visibleNotice != nil { try await dismissNotice() }
                reservedNoticeHeight = 0
            } catch {
                // Новая проверка уже управляет этой областью окна.
                return
            }
        }
    }

    private func showNotice(_ notice: ConnectionNotice) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let entrance = Animation.timingCurve(0.18, 0.78, 0.28, 1, duration: 0.29)
        noticeReadyAt = .now + (reduceMotion ? .zero : .milliseconds(290))
        withAnimation(reduceMotion ? nil : entrance) { visibleNotice = notice }
    }

    private func dismissNotice() async throws {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        noticeReadyAt = .now + (reduceMotion ? .zero : ConnectionNotice.exitDuration)
        withAnimation(reduceMotion ? nil : .easeIn(duration: 0.19)) { visibleNotice = nil }
        try await Task.sleep(until: noticeReadyAt, clock: .continuous)
        try Task.checkCancellation()
    }

    var selected: Campaign? { saved.selected }

    var chronicleCampaign: Campaign? {
        if discord.showsSession {
            guard let id = discord.companyID else { return nil }
            return Campaign(id: id, name: discord.companyName)
        }
        return selected
    }

    func refreshChronicle(force: Bool = false, update: ChronicleIndex.Update? = nil) {
        chronicle.refresh(campaign: chronicleCampaign, catalog: saved, force: force, update: update)
    }

    func showChronicle(_ tab: ChroniclerState.Tab) {
        let opening = chronicle.tab == nil
        refreshChronicle()
        chronicle.tab = tab
        guard opening, let window, let screen = window.screen ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let baseWidth = window.frame.width
        guard baseWidth >= 840, area.width >= baseWidth + 356 else { return }
        var frame = window.frame
        frame.size.width += 356
        frame.origin.x = min(max(area.minX, frame.minX), area.maxX - frame.width)
        addedPanelWidth = 356
        window.setFrame(frame, display: true)
    }

    func closeChronicle() {
        chronicle.tab = nil
        guard let window, addedPanelWidth > 0 else { return }
        var frame = window.frame
        frame.size.width = max(discord.showsSession ? 700 : 440, frame.width - addedPanelWidth)
        addedPanelWidth = 0
        window.setFrame(frame, display: true)
    }


    var canCreate: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func recordDiscord() {
        discord.returnToLauncher()
        guard let token = connection.tokenForRecording() else {
            feedback = "Проверьте подключение бота в настройках Discord."
            return
        }
        guard let company = selected, let channel else { return }
        guard WhisperModelStore.activeModel(settings: SettingsStore.load()) != nil else {
            feedback = "Скачайте модель Whisper в настройках распознавания."
            return
        }
        do {
            feedback = nil
            try discord.start(token: token, channelID: channel.channel.id, company: company)
        } catch { feedback = error.localizedDescription }
    }

    func applySessionAppearance(_ session: Bool) {
        window?.appearance = session ? nil : NSAppearance(named: .darkAqua)
        window?.titleVisibility = session ? .visible : .hidden
        window?.title = session ? "TableScribe" : "TableScribe — Компания"
        window?.contentMinSize = NSSize(width: session ? 700 : 440, height: 660)
        if session, let window, window.frame.width < 700 {
            window.setContentSize(NSSize(width: 700, height: window.contentView?.bounds.height ?? 660))
        }
    }

    func refreshRecognition() {
        refreshChronicle()
        let settings = SettingsStore.load()
        language = settings.language.isEmpty ? "auto" : settings.language
        technology = settings.recognitionTechnology
        switch technology {
        case .whisper:
            let model = WhisperModelStore.activeModel(settings: settings)
            modelName = model?.catalogModel?.title ?? model?.fileName
        case .fluidAudio:
            modelName = FluidModelStore.installed(settings.fluidModel) ? settings.fluidModel.title : nil
        }
    }

    func setLanguage(_ language: String) {
        var settings = SettingsStore.load()
        guard settings.language != language else { return }
        settings.language = language
        guard SettingsStore.save(settings) else {
            feedback = "Не удалось сохранить язык распознавания."
            return
        }
        feedback = nil
        refreshRecognition()
        languageChanged(language)
    }

    func reloadCampaigns() {
        let catalog = CampaignCatalog.load()
        if selected?.id != catalog.selected?.id { chosenChannelID = nil }
        saved = catalog
        refreshChronicle()
    }

    func select(_ campaign: Campaign) {
        var catalog = CampaignCatalog.load()
        catalog.select(campaign)
        do {
            try catalog.save()
            feedback = nil
        } catch { feedback = error.localizedDescription }
    }

    func beginCreation() {
        name = ""
        feedback = nil
        creating = true
    }

    func cancelCreation() {
        creating = false
        feedback = nil
    }

    func create() {
        guard creating, canCreate else { return }
        var catalog = CampaignCatalog.load()
        do {
            let campaign = try catalog.update(id: nil, name: name)
            catalog.select(campaign)
            try catalog.save()
            saved = catalog
            refreshChronicle()
            creating = false
            feedback = nil
        } catch { feedback = error.localizedDescription }
    }
}

private struct PartyFieldAnchor: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil

    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private struct PartyLauncherView: View {
    private enum Field { case campaign, channel }

    @ObservedObject var state: PartyLauncherState
    @ObservedObject var discord: DiscordRecording
    @ObservedObject var connection: DiscordBotConnection
    @ObservedObject var chronicle: ChroniclerState
    @ObservedObject var chronicleConnection: ChronicleConnection
    @ObservedObject private var updates = UpdateCoordinator.shared
    @ObservedObject private var analysis = SessionAnalysisCoordinator.shared
    let openSettings: () -> Void
    let openDiscordSettings: () -> Void
    let openAISettings: () -> Void
    let openChronicleSettings: () -> Void
    let openArchiveSettings: () -> Void
    @Environment(\.appearsActive) private var appearsActive
    @FocusState private var nameFocused: Bool
    @State private var settingsHovered = false
    @State private var openMenu: Field?
    @State private var hoveredField: Field?

    private let ink = Color(red: 0.94, green: 0.93, blue: 0.89)
    private let muted = Color(red: 0.76, green: 0.77, blue: 0.74)

    var body: some View {
        GeometryReader { geometry in
            let wide = chronicle.tab != nil && geometry.size.width >= 1196
            HStack(spacing: 0) {
                mainContent(wide: wide)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topTrailing) {
                        if chronicle.tab != nil && !wide && !discord.showsSession {
                            ZStack(alignment: .topTrailing) {
                                Color.black.opacity(0.23)
                                    .onTapGesture { state.closeChronicle() }
                                panel
                                    .frame(width: min(356, geometry.size.width - 28), height: max(300, geometry.size.height - 70))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                                    .shadow(color: .black.opacity(0.45), radius: 16)
                                    .padding(.top, 48).padding(.trailing, 14)
                            }
                        }
                    }
                if wide {
                    panel.frame(width: 356)
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .onAppear { state.refreshChronicle() }
        .onChange(of: discord.showsSession) { _, visible in
            state.applySessionAppearance(visible)
            state.refreshChronicle()
        }
        .onChange(of: chronicleConnection.provider) { previous, current in
            if previous != nil && previous != current { chronicle.clearChat() }
        }
        .onChange(of: chronicleConnection.status) { _, status in
            if status != .available { chronicle.cancelQuestion() }
        }
        .onReceive(NotificationCenter.default.publisher(for: HistoryStore.archiveDidFinish)) { event in
            state.refreshChronicle(force: true, update: event.userInfo?["update"] as? ChronicleIndex.Update)
        }
        .onReceive(NotificationCenter.default.publisher(for: ChronicleIndex.didRebuild)) { event in
            if let update = event.object as? ChronicleIndex.Update, update.scope == chronicle.scope {
                state.refreshChronicle(force: true, update: update)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: SessionAnalysisCoordinator.didPublish)) { _ in
            state.refreshChronicle(force: true)
        }
        .onExitCommand {
            if openMenu == nil, chronicle.tab != nil {
                if chronicle.showReasoning { chronicle.showReasoning = false }
                else if !chronicle.dismissSource() { state.closeChronicle() }
            }
        }
    }

    private func mainContent(wide: Bool) -> some View {
        Group {
            if discord.showsSession {
                DiscordSessionView(recording: discord, retry: state.recordDiscord,
                    chroniclerOpen: chronicle.tab != nil, replacesParticipants: chronicle.tab != nil && !wide,
                    openChronicler: { state.showChronicle(.chronicler) },
                    analysisStatus: finalAnalysisStatus,
                    analysisOptions: chronicle.analysisOptions,
                    analysisProviderConfigured: chronicle.analysisProviderConfigured,
                    analysisLoading: chronicle.refreshingArchive || HistoryStore.shared.hasPendingArchiveJobs,
                    startAnalysis: { if let session = finalSession { chronicle.startAnalysis(session) } },
                    openAnalysisSettings: openChronicleSettings,
                    openArchiveSettings: openArchiveSettings,
                    openChronicle: { discord.returnToLauncher(); state.showChronicle(.chronicle) }) {
                    if chronicle.tab != nil && !wide { panel }
                }
            } else {
                launcher
            }
        }
    }

    private var finalSession: CampaignChronicle.Session? {
        guard case .ready(let file, _) = discord.state,
              let id = UUID(uuidString: file.deletingLastPathComponent().lastPathComponent) else { return nil }
        return chronicle.sessions.first { $0.id == id }
    }

    private var finalAnalysisStatus: SessionAnalysis.Status? {
        finalSession.map { chronicle.analysisStatus($0, coordinator: analysis) }
    }

    private var panel: some View {
        ChroniclerPanel(model: chronicle, connection: chronicleConnection,
            campaignName: state.chronicleCampaign?.name, openAISettings: openChronicleSettings,
            openArchiveSettings: openArchiveSettings, refresh: { state.refreshChronicle(force: true) },
            close: state.closeChronicle)
    }

    private var launcher: some View {
        VStack(spacing: 0) {
            form
                .frame(maxWidth: 470)
                .padding(.horizontal, 16)
                .padding(.top, state.creating ? 22 : (chronicle.latest != nil && chronicle.phase == .loaded ? 64 : 10))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            recognitionProfile
                .padding(.horizontal, 16)
                .padding(.bottom, 13)
        }
        .foregroundStyle(ink)
        .background { PartyTavernScene(clock: state.sceneClock).accessibilityHidden(true) }
        .overlay(alignment: .topTrailing) {
            let highlighted = appearsActive && settingsHovered
            HStack(spacing: 10) {
                if !state.creating {
                    Button { state.showChronicle(.chronicler) } label: {
                        Label("Летописец", systemImage: "book")
                            .font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(chronicle.tab != nil ? Color(hex: 0x364535) : .black.opacity(0.52),
                                        in: RoundedRectangle(cornerRadius: 8))
                            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(ink.opacity(chronicle.tab != nil ? 0.65 : 0.32)) }
                    }
                    .buttonStyle(.plain)
                    .help("Летописец")
                }
                Button(action: openSettings) {
                Label("Настройки", systemImage: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .labelStyle(.iconOnly)
                    .frame(width: 30, height: 28)
                    .background(
                        highlighted ? Color(hex: 0x303735) : .black.opacity(0.52),
                        in: RoundedRectangle(cornerRadius: 8)
                    )
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(ink.opacity(highlighted ? 0.55 : 0.25)) }
                    .animation(partyHoverAnimation, value: highlighted)
                    .contentShape(RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .help("Настройки")
                .onHover { settingsHovered = $0 }
            }
            .padding(.top, 10)
            .padding(.trailing, 15)
        }
        .overlayPreferenceValue(PartyFieldAnchor.self) { menuOverlay($0) }
        .onChange(of: appearsActive) { _, active in
            if !active { openMenu = nil }
        }
        .onChange(of: state.selected?.id) { openMenu = nil }
        .onChange(of: state.channels.count) {
            if openMenu == .channel { openMenu = nil }
        }
        .disabled(updates.presentation == .launcher)
        .accessibilityHidden(updates.presentation == .launcher)
        .overlay(alignment: .topTrailing) {
            if updates.presentation != .launcher {
                ZStack(alignment: .topTrailing) {
                    Color.clear.allowsHitTesting(false)
                    if let notice = state.visibleNotice {
                        ConnectionNoticeView(notice: notice, openDiscord: openDiscordSettings, openAI: openAISettings)
                            .transition(.asymmetric(
                                insertion: .offset(x: 42).combined(with: .opacity),
                                removal: .offset(x: 36).combined(with: .opacity)
                            ))
                    }
                }
                .frame(height: state.reservedNoticeHeight)
                .padding(.trailing, 16)
                .padding(.top, 50)
            }
        }
        .overlay(alignment: .top) {
            if !state.creating, let release = updates.bannerRelease, updates.presentation != .launcher {
                PartyUpdateBanner(release: release, later: updates.dismissBanner) {
                    updates.showDetails(.launcher)
                }
                .padding(.horizontal, 15)
                .padding(.top, state.reservedNoticeHeight > 0 ? state.reservedNoticeHeight + 58 : 50)
            }
        }
        .overlay {
            if updates.presentation == .launcher {
                ZStack {
                    Color.black.opacity(0.65)
                    UpdatePanelContent(updates: updates, partyStyle: true)
                        .padding(.horizontal, 16)
                }
            }
        }
        .ignoresSafeArea()
    }

    private var form: some View {
        VStack(spacing: 0) {
            Text(state.creating ? "Новая компания" : "Table Scribe")
                .font(partyLettering(state.creating ? 48 : 62))
                .shadow(color: .black.opacity(0.7), radius: 3, y: 2)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, state.creating ? 12 : 22)
            if state.creating {
                companyNameInput.frame(width: 370)
                    .onAppear { nameFocused = true }
                Button("Создать", action: state.create)
                    .buttonStyle(PartyStartButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .disabled(!state.canCreate)
                    .padding(.top, 14)
                Button("Отменить", action: state.cancelCreation)
                    .buttonStyle(PartyStartButtonStyle(cancel: true))
                    .keyboardShortcut(.cancelAction)
                    .padding(.top, 8)
            } else {
                selector(.campaign, label: "Компания", value: state.selected?.name,
                         placeholder: "Выберите компанию") {
                    if let campaign = state.selected {
                        Text(campaign.name)
                    } else {
                        Text("Выберите компанию").foregroundStyle(muted)
                    }
                }.frame(width: 370)
                discordControls.padding(.top, 12)
            }

            if let message = state.feedback {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(muted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
            }
        }
    }

    @ViewBuilder private var channelLabel: some View {
        switch connection.status {
        case .idle, .checking:
            Text("Загружаем каналы…")
            Spacer()
            DiscordConnectionSpinner(color: Color(hex: 0xe3d3af))
        case .failed, .missingToken:
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(hex: 0xffab8d))
            Text("Нет связи с Discord")
        case .connected(_, .failed):
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Color(hex: 0xffab8d))
            Text("Не удалось загрузить каналы")
        case .connected(_, .available):
            if state.channels.count == 0 {
                Text("Нет доступных каналов")
            } else {
                if let selection = state.channel {
                    Text(selection.server).foregroundStyle(muted).frame(maxWidth: 125, alignment: .leading).fixedSize()
                    Image(systemName: "chevron.right").font(.system(size: 8)).foregroundStyle(muted)
                    Text(selection.channel.name)
                } else {
                    Text("Выберите голосовой канал").foregroundStyle(muted)
                }
            }
        }
    }

    private func refreshChannels() {
        openMenu = nil
        Task { await connection.check() }
    }

    @ViewBuilder private var channelHelp: some View {
        switch connection.status {
        case .connected(_, .available) where state.channels.count == 0:
            VStack(spacing: 3) {
                Text("Проверьте права бота на просмотр канала и подключение.")
                    .underline(false)
                    .foregroundStyle(muted)
                Button("Обновить список", action: refreshChannels)
            }
        case .failed, .connected(_, .failed):
            HStack(spacing: 8) {
                Button("Повторить проверку", action: refreshChannels)
                Text("·").underline(false)
                Button("Открыть настройки Discord", action: openDiscordSettings)
            }
        case .missingToken:
            Button("Открыть настройки Discord", action: openDiscordSettings)
        default: EmptyView()
        }
    }

    private var discordControls: some View {
        VStack(spacing: 8) {
            selector(.channel, label: "Голосовой канал Discord", value: state.channel?.title,
                     placeholder: "Канал не выбран", available: state.channels.count > 0) {
                channelLabel
            }.frame(width: 370)
            recapBanner
                .padding(.top, 12)
            Button("Начать сессию", action: state.recordDiscord)
                .buttonStyle(PartyStartButtonStyle())
                .disabled(state.selected == nil || state.channel == nil || discord.isCapturing)
                .keyboardShortcut(openMenu == nil && chronicle.tab == nil ? .defaultAction : nil)
                .padding(.top, 14)
            Color.clear.frame(height: 17)
                .overlay(alignment: .top) {
                    channelHelp
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: 0xe3c9a0))
                        .underline()
                        .fixedSize(horizontal: false, vertical: true)
                }
        }
    }

    @ViewBuilder private var recapBanner: some View {
        if let latest = chronicle.latest, chronicle.phase == .loaded {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "book").font(.system(size: 23)).foregroundStyle(Color(hex: 0xe3ce9f))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("В прошлой серии").font(.system(size: 16, weight: .semibold))
                        Text("Сессия \(latest.number) · \(chronicleDate(latest.date))")
                            .font(.system(size: 12)).foregroundStyle(muted).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if chronicle.collapsed { chronicleLink }
                    Button {
                        withAnimation(partyHoverAnimation) { chronicle.collapsed.toggle() }
                    } label: {
                        Image(systemName: chronicle.collapsed ? "chevron.down" : "chevron.up")
                            .font(.system(size: 12, weight: .medium)).frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(chronicle.collapsed ? "Развернуть" : "Свернуть")
                }
                if !chronicle.collapsed {
                    Text(latest.summary.isEmpty
                         ? (chronicle.analysisStatus(latest, coordinator: analysis).running ? "Идёт анализ сессии. За прогрессом можно следить в «Хронике»." : "Для этой сессии нет саммари. В хронике доступен полный файл.")
                         : chronicleReadable(latest.summary))
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    chronicleLink
                }
            }
            .padding(.horizontal, 19)
            .padding(.vertical, 15)
            .background {
                PartyPlateShape()
                    .fill(Color(hex: 0xc3ac80))
                    .overlay { PartyPlateShape().fill(Color(hex: 0x212119)).padding(1) }
            }
            .frame(maxWidth: 470)
        }
    }

    private var chronicleLink: some View {
        Button { state.showChronicle(.chronicle) } label: {
            HStack(spacing: 5) {
                Text("Открыть хронику")
                Image(systemName: "chevron.right").font(.system(size: 10))
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Color(hex: 0xadd5bc))
        }
        .buttonStyle(.plain)
        .help("Открыть хронику выбранной кампании")
    }

    private func selector<Content: View>(_ field: Field, label: String, value: String?,
                                         placeholder: String, available: Bool = true,
                                         @ViewBuilder content: () -> Content) -> some View {
        let isOpen = openMenu == field
        let enabled = available && !discord.isCapturing
        return fieldLabel(label) {
            Button {
                withAnimation(.easeOut(duration: 0.14)) { openMenu = isOpen ? nil : field }
            } label: {
                HStack(spacing: 8) {
                    content()
                    if available {
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.down").font(.system(size: 10))
                            .rotationEffect(.degrees(isOpen ? 180 : 0))
                    }
                }
                .font(.system(size: 13))
                .lineLimit(1)
                .padding(.horizontal, 15)
                .frame(maxWidth: .infinity, minHeight: 39, alignment: .leading)
                .background {
                    PartyPlate(primary: false, highlighted: appearsActive && enabled && (hoveredField == field || isOpen))
                }
                .contentShape(PartyPlateShape())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .accessibilityValue(value ?? placeholder)
            .help(value ?? label)
            .disabled(!enabled)
            .onHover { hovering in
                if hovering { hoveredField = field }
                else if hoveredField == field { hoveredField = nil }
            }
            .anchorPreference(key: PartyFieldAnchor.self, value: .bounds) { isOpen ? $0 : nil }
        }
    }

    @ViewBuilder private func menuOverlay(_ anchor: Anchor<CGRect>?) -> some View {
        if let field = openMenu, let anchor {
            GeometryReader { proxy in
                let bounds = proxy[anchor]
                let top = bounds.maxY + 8
                Color.clear.contentShape(Rectangle()).onTapGesture { openMenu = nil }
                menu(for: field, availableHeight: proxy.size.height - top - 33)
                    .frame(width: bounds.width)
                    .offset(x: bounds.minX, y: top)
            }
        }
    }

    @ViewBuilder private func menu(for field: Field, availableHeight: CGFloat) -> some View {
        switch field {
        case .campaign:
            let campaigns = state.saved.campaigns
            PartySelectionMenu<Campaign>(
                selectedID: state.selected?.id, availableHeight: availableHeight,
                showsSearch: campaigns.count > 8, searchPrompt: "Найти компанию",
                noResults: "Компании не найдены", rowSymbol: "book.closed", itemName: \.name,
                matching: { text in
                    let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let matches = query.isEmpty ? campaigns : campaigns.filter { $0.name.localizedStandardContains(query) }
                    return matches.isEmpty ? [] : [.init(id: "campaigns", name: nil, items: matches)]
                },
                select: { campaign in
                    openMenu = nil
                    state.select(campaign)
                },
                actionTitle: "Добавить компанию", actionSymbol: "plus",
                action: {
                    openMenu = nil
                    state.beginCreation()
                },
                dismiss: { openMenu = nil }
            )
        case .channel:
            if state.channels.count > 0 {
                PartySelectionMenu<DiscordSetup.VoiceChannel>(
                    selectedID: state.channel?.channel.id, availableHeight: availableHeight,
                    showsSearch: state.channels.showsSearch, searchPrompt: "Найти канал или сервер",
                    noResults: "Каналы не найдены", rowSymbol: "speaker.wave.2", itemName: \.name,
                    matching: { text in
                        state.channels.matching(text).map { .init(id: $0.id, name: $0.name, items: $0.channels) }
                    },
                    select: { channel in
                        state.chosenChannelID = channel.id
                        openMenu = nil
                    },
                    actionTitle: "Обновить список", actionSymbol: "arrow.clockwise",
                    action: refreshChannels, dismiss: { openMenu = nil }
                )
            }
        }
    }

    private func fieldLabel<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: 13, weight: .semibold))
            content()
        }
    }

    private var companyNameInput: some View {
        fieldLabel("Название компании") {
            TextField("Введите название", text: $state.name)
                .textFieldStyle(.plain)
                .focused($nameFocused)
                .accessibilityLabel("Название компании")
                .padding(.horizontal, 15)
                .frame(height: 39)
                .background { PartyPlate(primary: false, highlighted: false) }
                .overlay {
                    PartyPlateShape().stroke(ink.opacity(nameFocused ? 0.55 : 0), lineWidth: 1)
                        .allowsHitTesting(false)
                }
        }
    }

    private var recognitionProfile: some View {
        HStack(spacing: 16) {
            HStack(spacing: 4) {
                Text("Технология:").foregroundStyle(muted)
                Text(state.technology == .whisper ? "Whisper" : "FluidAudio")
            }.fixedSize()
            HStack(spacing: 4) {
                Text("Модель:").foregroundStyle(muted).fixedSize()
                Text(state.modelName ?? "Не выбрана").lineLimit(1)
                    .help(state.modelName ?? "Не выбрана")
            }
            HStack(spacing: 4) {
                Text("Язык:").foregroundStyle(muted)
                PartySelector(label: "Язык распознавания",
                              value: PartyLauncherState.languages.first { $0.0 == state.language }?.1 ?? state.language,
                              options: PartyLauncherState.languages.map { code, title in
                    .init(title: title, checked: code == state.language) { state.setLanguage(code) }
                })
                .frame(width: 100)
            }.fixedSize()
        }
        .font(partyLettering(14))
        .foregroundStyle(muted)
        .frame(maxWidth: .infinity, alignment: .leading)
        .shadow(color: .black, radius: 2, y: 1)
    }
}

private struct PartyMenuOption {
    let title: String
    let checked: Bool
    let action: () -> Void
}

private struct PartySelector: View {
    let label: String
    let value: String
    let options: [PartyMenuOption]
    @Environment(\.appearsActive) private var appearsActive
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            Text(value).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 7))
        }
        .frame(maxWidth: .infinity, minHeight: 23, alignment: .leading)
        .opacity(appearsActive && (hovered || open) ? 1 : 0.84)
        .animation(partyHoverAnimation, value: appearsActive && (hovered || open))
        .accessibilityHidden(true)
        .overlay {
            PartyMenuButton(label: label, value: value, options: options, isOpen: $open, isHovered: $hovered)
        }
    }
}

private struct PartyMenuButton: NSViewRepresentable {
    let label: String
    let value: String
    let options: [PartyMenuOption]
    @Binding var isOpen: Bool
    @Binding var isHovered: Bool

    func makeCoordinator() -> Coordinator { Coordinator(owner: self) }

    func makeNSView(context: Context) -> HoverButton {
        let button = HoverButton(title: "", target: context.coordinator, action: #selector(Coordinator.showMenu(_:)))
        button.isBordered = false
        button.setAccessibilityRole(.popUpButton)
        button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                              owner: button, userInfo: nil))
        return button
    }

    func updateNSView(_ button: HoverButton, context: Context) {
        context.coordinator.owner = self
        button.onHover = { isHovered = $0 }
        button.setAccessibilityLabel(label)
        button.setAccessibilityValue(value)
        button.toolTip = value
    }

    final class HoverButton: NSButton {
        var onHover: ((Bool) -> Void)?
        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) { onHover?(false) }

        func refreshHover() {
            guard let window, window.isKeyWindow else { onHover?(false); return }
            onHover?(visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)))
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSMenuDelegate {
        var owner: PartyMenuButton
        private weak var menuButton: HoverButton?
        init(owner: PartyMenuButton) { self.owner = owner }

        @objc func showMenu(_ sender: HoverButton) {
            guard let window = sender.window else { return }
            menuButton = sender
            let menu = NSMenu()
            menu.minimumWidth = sender.bounds.width
            menu.delegate = self
            for option in owner.options {
                let item = NSMenuItem(title: option.title, action: #selector(choose(_:)), keyEquivalent: "")
                item.target = self
                item.state = option.checked ? .on : .off
                item.representedObject = option.action
                menu.addItem(item)
            }
            let frame = window.convertToScreen(sender.convert(sender.bounds, to: nil))
            let gap: CGFloat = 8
            var top = frame.minY - gap
            if let screen = window.screen, top - menu.size.height < screen.visibleFrame.minY,
               frame.maxY + gap + menu.size.height <= screen.visibleFrame.maxY {
                top = frame.maxY + gap + menu.size.height
            }
            menu.popUp(positioning: nil, at: NSPoint(x: frame.minX, y: top), in: nil)
        }

        func menuWillOpen(_ menu: NSMenu) { owner.isOpen = true }
        func menuDidClose(_ menu: NSMenu) {
            menuButton?.refreshHover()
            owner.isOpen = false
        }

        @objc private func choose(_ item: NSMenuItem) {
            (item.representedObject as? () -> Void)?()
        }
    }
}

private struct PartyStartButtonStyle: ButtonStyle {
    var cancel = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(partyLettering(26))
            .frame(width: 220, height: 49)
            .foregroundStyle(.white.opacity(enabled ? 0.96 : 0.55))
            .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
            .background {
                PartyPlate(primary: true, cancel: cancel, enabled: enabled, highlighted: hovering || configuration.isPressed)
            }
            .onHover { hovering = $0 }
            .offset(y: configuration.isPressed ? 1 : 0)
    }
}

private func partyLettering(_ size: CGFloat) -> Font {
    .custom("Cochin-Italic", fixedSize: size)
}

private let partyHoverAnimation = Animation.easeInOut(duration: 0.18)

private struct PartyPlate: View {
    let primary: Bool
    var cancel = false
    var enabled = true
    var highlighted: Bool

    var body: some View {
        let colors: [Color] = !enabled ? [.init(hex: 0x222927), .init(hex: 0x222927)]
            : cancel ? [.init(hex: 0x632e3c), .init(hex: 0x40202a)]
            : primary ? [.init(hex: 0x36574d), .init(hex: 0x213b32)]
                      : [.init(hex: 0x303735), .init(hex: 0x171d1c)]
        let hoverColors: [Color] = cancel ? [.init(hex: 0x79404e), .init(hex: 0x542a37)]
            : primary ? [.init(hex: 0x47705e), .init(hex: 0x2d4d40)]
                                           : [.init(hex: 0x414c47), .init(hex: 0x242d29)]
        PartyPlateShape()
            .fill(LinearGradient(colors: [.init(hex: 0xbeb49a), .init(hex: 0x5f5e54)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay {
                PartyPlateShape()
                    .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
                    .overlay {
                        PartyPlateShape()
                            .fill(LinearGradient(colors: hoverColors, startPoint: .top, endPoint: .bottom))
                            .opacity(highlighted && enabled ? 1 : 0)
                            .animation(partyHoverAnimation, value: highlighted && enabled)
                    }
                    .padding(1)
            }
    }
}

private struct ConnectionNoticeView: View {
    let notice: ConnectionNotice
    let openDiscord: () -> Void
    let openAI: () -> Void
    private let ink = Color(hex: 0xf2efe6)

    var body: some View {
        let single = notice.rows.count == 1 ? notice.rows.first : nil
        let (_, _, edge, rim, top, bottom) = appearance(single?.phase ?? .checking)
        VStack(spacing: 0) {
            ForEach(notice.rows) { item in
                row(item.title, item.phase, isBot: item.id == .discord)
            }
        }
        .overlay {
            if single == nil {
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1).allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 14)
        .frame(width: 264, height: single == nil ? 76 : 46)
        .font(.system(size: 13, weight: .medium))
        .background {
            PartyPlateShape()
                .fill(LinearGradient(colors: [Color(hex: edge), Color(hex: rim)], startPoint: .top, endPoint: .bottom))
                .overlay {
                    PartyPlateShape()
                        .fill(LinearGradient(colors: [Color(hex: top), Color(hex: bottom)],
                                             startPoint: .top, endPoint: .bottom))
                        .padding(1)
                }
                .shadow(color: .black.opacity(0.35), radius: 5, y: 3)
        }
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func icon(_ phase: ConnectionNotice.Phase) -> some View {
        let (symbol, accent, _, _, _, _) = appearance(phase)
        return Group {
            if phase == .checking {
                DiscordConnectionSpinner(color: Color(hex: accent))
            } else {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium))
            }
        }
        .frame(width: 18, height: 18)
        .foregroundStyle(Color(hex: accent))
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func row(_ title: String, _ phase: ConnectionNotice.Phase, isBot: Bool) -> some View {
        let content = HStack(spacing: 9) {
            icon(phase)
            Text(title).foregroundStyle(ink).lineLimit(1).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(phase.title).font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(hex: appearance(phase).1)).fixedSize()
        }
        .frame(height: 36)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        if phase == .failure {
            Button(action: isBot ? openDiscord : openAI) { content }
                .buttonStyle(.plain)
                .help(isBot ? "Открыть настройки Discord" : "Открыть настройки AI-провайдеров")
        } else {
            content.help(title)
        }
    }

    private func appearance(_ phase: ConnectionNotice.Phase) -> (String, UInt32, UInt32, UInt32, UInt32, UInt32) {
        switch phase {
        case .checking:
            return ("", 0xe3d3af, 0xbdb397, 0x706956, 0x282b27, 0x191c1b)
        case .success:
            return ("checkmark.circle", 0xa4e8bb, 0x92bfa5, 0x537768, 0x283e36, 0x152925)
        case .failure:
            return ("exclamationmark.triangle", 0xffab8d, 0xd6927b, 0x86513e, 0x472a23, 0x2b1d19)
        }
    }
}

private struct DiscordConnectionSpinner: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.85) / 0.85
            Circle()
                .strokeBorder(color.opacity(0.25), lineWidth: 1.7)
                .overlay {
                    Circle()
                        .trim(from: 0, to: 0.25)
                        .stroke(color, style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
                        .padding(0.85)
                        .rotationEffect(.degrees(reduceMotion ? -90 : turn * 360))
                }
                .frame(width: 16, height: 16)
        }
    }
}

private struct PartyPlateShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cut = min(7, rect.width / 2, rect.height / 2)
        return Path { path in
            path.addLines([
                CGPoint(x: rect.minX + cut, y: rect.minY), CGPoint(x: rect.maxX - cut, y: rect.minY),
                CGPoint(x: rect.maxX, y: rect.minY + cut),
                CGPoint(x: rect.maxX, y: rect.maxY - cut), CGPoint(x: rect.maxX - cut, y: rect.maxY),
                CGPoint(x: rect.minX + cut, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY - cut),
                CGPoint(x: rect.minX, y: rect.minY + cut)
            ])
            path.closeSubpath()
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}
