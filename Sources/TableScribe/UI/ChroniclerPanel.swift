import AppKit
import Combine
import SwiftUI

@MainActor
final class ChroniclerState: ObservableObject {
    enum Tab: String, CaseIterable {
        case chronicler, chronicle
        var title: String { self == .chronicler ? "Летописец" : "Хроника" }
        var icon: String { self == .chronicler ? "text.bubble" : "book" }
    }
    enum ArchivePhase: Equatable {
        case loading, loaded, unavailable(String)
    }
    @Published private(set) var scope: CampaignChronicle.Scope?
    @Published private(set) var sessions: [CampaignChronicle.Session] = []
    @Published private(set) var refreshingArchive = false
    @Published private(set) var analysisOptions = MarkdownArchive.Options()
    @Published private(set) var analysisProviderConfigured = false
    @Published private(set) var analysisSnapshots: [UUID: SessionAnalysis.Status] = [:]
    @Published private(set) var phase: ArchivePhase = .loading
    @Published var draft = ""
    @Published var search = ""
    @Published var collapsed = false
    @Published var tab: Tab? {
        didSet {
            if tab != .chronicler { dismissSource() }
            else if oldValue != tab, !refreshingArchive { prepareIndex() }
        }
    }
    @Published private(set) var sourceBrowser = ChronicleSourceBrowser()
    @Published private var conversation = ChronicleConversation()
    var messages: [ChronicleConversation.Exchange] { conversation.messages }
    var asking: Bool { conversation.active != nil }
    var scrollOnCompletion: Bool { conversation.scrollOnCompletion }
    @Published var fileError: String?
    @Published private(set) var revision = UUID()
    private var archiveTask: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private var questionTask: Task<Void, Never>?

    var latest: CampaignChronicle.Session? { sessions.first }

    func refresh(campaign: Campaign?, catalog: CampaignCatalog, force: Bool = false) {
        let settings = SettingsStore.loadSaved()
        analysisOptions = settings?.markdownOptions ?? .init()
        analysisProviderConfigured = settings?.archiveProvider?.isConfiguredForArchive == true
        let next: CampaignChronicle.Scope
        do {
            next = try CampaignChronicle.Scope(campaign: campaign, catalog: catalog, archive: settings?.historyArchiveFolder)
        } catch {
            if scope != nil { reset() }
            scope = nil
            refreshingArchive = false
            sessions = []
            phase = .unavailable(error.localizedDescription)
            return
        }
        let changed = next != scope
        guard changed || force else { return }
        if changed { reset() }
        scope = next
        archiveTask?.cancel()
        refreshingArchive = true
        if changed || phase != .loaded { phase = .loading }
        let settled = SessionAnalysisCoordinator.shared.settled(in: next)
        let read = Task.detached(priority: .utility) {
            let sessions = try CampaignChronicle.load(next)
            var snapshots: [UUID: SessionAnalysis.Status] = [:]
            for session in sessions {
                try Task.checkCancellation()
                snapshots[session.id] = SessionAnalysis.inspect(session, scope: next)
            }
            return (sessions, snapshots)
        }
        archiveTask = Task { [weak self] in
            do {
                let found = try await withTaskCancellationHandler(operation: { try await read.value }, onCancel: { read.cancel() })
                guard let self, !Task.isCancelled, self.scope == next else { return }
                self.sessions = found.0
                self.analysisSnapshots = found.1
                SessionAnalysisCoordinator.shared.clearSettled(settled)
                self.refreshingArchive = false
                self.phase = .loaded
                if self.tab == .chronicler || self.indexTask != nil { self.prepareIndex() }
            } catch {
                guard let self, !Task.isCancelled, self.scope == next else { return }
                self.cancelQuestion()
                self.refreshingArchive = false
                self.sessions = []
                self.phase = .unavailable(error.localizedDescription)
            }
        }
    }

    private func prepareIndex() {
        indexTask?.cancel()
        guard let scope, phase == .loaded, SettingsStore.loadSaved()?.chronicleProvider?.kind == .chatgpt else { return }
        let history = HistoryStore.shared.entries
        indexTask = Task.detached(priority: .utility) { [sessions] in
            do {
                let start = ProcessInfo.processInfo.systemUptime
                let archive = try CodexArchive(sessions: sessions, scope: scope, history: history)
                let stats = try await ChronicleIndex.shared.prepare(archive)
                let duration = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                Log.write("chronicle index: rows=\(stats.rows) skipped=\(stats.skipped) changed=\(stats.changed) ms=\(duration)")
            } catch is CancellationError {
            } catch {
                // A question checks its own snapshot again before launching the model.
                Log.write("chronicle index: preparation failed")
            }
        }
    }

    private func reset() {
        indexTask?.cancel()
        indexTask = nil
        archiveTask?.cancel()
        cancelQuestion()
        conversation = ChronicleConversation()
        draft = ""
        search = ""
        sourceBrowser = ChronicleSourceBrowser()
        collapsed = false
        sessions = []
        analysisSnapshots = [:]
        fileError = nil
        revision = UUID()
    }

    func toggleSources(_ exchangeID: UUID) { sourceBrowser.toggle(exchangeID) }

    func openSource(_ link: ChronicleSourceBrowser.Link) {
        guard tab == .chronicler,
              let answer = messages.first(where: { $0.id == link.exchangeID })?.answer else { return }
        sourceBrowser.open(link, sources: answer.sources)
    }

    func moveSource(_ step: Int) { sourceBrowser.move(step) }

    @discardableResult
    func dismissSource() -> Bool {
        guard sourceBrowser.selection != nil else { return false }
        return sourceBrowser.dismiss()
    }

    func cancelQuestion() {
        if let id = conversation.active?.id {
            ChronicleDiagnostics.shared.finish(id, result: .failure(CancellationError()))
        }
        questionTask?.cancel()
        questionTask = nil
        if let question = conversation.cancel(), draft.isEmpty { draft = question }
    }

    func send(connection: ChronicleConnection, retry: UUID? = nil) {
        guard !asking, sourceBrowser.selection == nil, let scope, phase == .loaded, !sessions.isEmpty,
              let provider = connection.provider, provider.isConfiguredForArchive,
              connection.status == .available,
              SettingsStore.loadSaved()?.chronicleProvider == provider,
              let attempt = conversation.begin(draft: draft, retry: retry) else { return }
        let revision = connection.revision
        if retry == nil { draft = "" }
        let id = attempt.id
        ChronicleDiagnostics.shared.begin(id, kind: provider.kind)
        questionTask = Task { [weak self] in
            do {
                let read = Task.detached(priority: .utility) { try CampaignChronicle.load(scope) }
                let loaded = try await withTaskCancellationHandler(operation: { try await read.value }, onCancel: { read.cancel() })
                guard let self, !Task.isCancelled, self.conversation.active?.id == id else { return }
                self.sessions = loaded
                ChronicleDiagnostics.shared.update(id, sessions: loaded.count)
                let check: @MainActor () throws -> Void = {
                    try Task.checkCancellation()
                    guard self.conversation.active?.id == id, self.scope == scope,
                          connection.revision == revision, connection.status == .available,
                          SettingsStore.loadSaved()?.chronicleProvider == provider,
                          self.scopeStillCurrent(scope) else { throw CancellationError() }
                }
                try check()
                let answer = try await ChronicleAgent.answer(question: attempt.exchange.question, scope: scope,
                                                              sessions: loaded, provider: provider,
                                                              history: provider.kind == .chatgpt ? HistoryStore.shared.entries : [],
                                                              progress: { ChronicleDiagnostics.shared.update(id, metrics: $0) },
                                                              check: check)
                try check()
                ChronicleDiagnostics.shared.finish(id, result: .success(answer))
                self.conversation.finish(id, result: .success(answer))
            } catch {
                guard let self, self.conversation.active?.id == id else { return }
                if error is CancellationError || Task.isCancelled { self.cancelQuestion() }
                else {
                    ChronicleDiagnostics.shared.finish(id, result: .failure(error))
                    self.conversation.finish(id, result: .failure(error))
                }
            }
        }
    }

    private func scopeStillCurrent(_ scope: CampaignChronicle.Scope) -> Bool {
        guard let current = try? CampaignChronicle.Scope(campaign: Campaign(id: scope.campaignID, name: scope.name),
                          catalog: CampaignCatalog.load(), archive: SettingsStore.loadSaved()?.historyArchiveFolder) else { return false }
        return current == scope
    }

    func analysisStatus(_ session: CampaignChronicle.Session, coordinator: SessionAnalysisCoordinator) -> SessionAnalysis.Status {
        if let scope, let live = coordinator.jobs[SessionAnalysis.Key(scope, session.id)] {
            return live
        }
        return analysisSnapshots[session.id] ?? .init(summaryReady: !session.summary.isEmpty)
    }

    func startAnalysis(_ session: CampaignChronicle.Session) {
        guard let scope, scopeStillCurrent(scope) else { return }
        let coordinator = SessionAnalysisCoordinator.shared
        coordinator.start(session, scope: scope, previous: analysisStatus(session, coordinator: coordinator))
    }

    func openFile(_ session: CampaignChronicle.Session) {
        guard let scope, scopeStillCurrent(scope) else { return }
        Task { [weak self] in
            do {
                let file = try await Task.detached(priority: .utility) { try CampaignChronicle.validate(session, in: scope) }.value
                guard let self, self.scope == scope, self.scopeStillCurrent(scope) else { return }
                if !NSWorkspace.shared.open(file) { self.fileError = "Не удалось открыть Markdown-файл." }
            } catch {
                guard let self, self.scope == scope else { return }
                self.fileError = error.localizedDescription
            }
        }
    }
}

struct ChroniclerPanel: View {
    @ObservedObject var model: ChroniclerState
    @ObservedObject var connection: ChronicleConnection
    @ObservedObject private var analysis = SessionAnalysisCoordinator.shared
    let campaignName: String?
    let openAISettings: () -> Void
    let openArchiveSettings: () -> Void
    let refresh: () -> Void
    let close: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var inputFocused: Bool
    @FocusState private var sourceFocus: ChronicleSourceBrowser.Link?
    @State private var restoreSourceFocus = false
    private var inspecting: Bool { model.sourceBrowser.selection != nil }

    private var accent: Color { colorScheme == .dark ? Color(hex: 0xa2d4b8) : Color(hex: 0x246b50) }
    private var surface: Color { colorScheme == .dark ? Color(hex: 0x282820) : Color(hex: 0xf7f8f6) }
    private var paper: Color { colorScheme == .dark ? Color(hex: 0x20201c) : .white }
    private var tabTrack: Color { colorScheme == .dark ? Color(hex: 0x3e3e35) : Color(hex: 0xe9ebe7) }
    private var selectedTab: Color { colorScheme == .dark ? Color(hex: 0x545448) : .white }
    private var canAsk: Bool {
        guard model.phase == .loaded, !model.sessions.isEmpty, let profile = connection.provider,
              profile.isConfiguredForArchive, connection.status == .available else { return false }
        return true
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 0) {
                    ForEach(ChroniclerState.Tab.allCases, id: \.self) { tab in
                        let selected = (model.tab ?? .chronicler) == tab
                        Button { model.tab = tab } label: {
                            Label(tab.title, systemImage: tab.icon)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                                .foregroundStyle(selected && colorScheme == .light ? accent : Color.primary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 27)
                                .background(selected ? selectedTab : .clear, in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(3)
                .background(tabTrack, in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.13)) }
                .accessibilityLabel("Раздел")
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Закрыть панель")
                .accessibilityLabel("Закрыть панель")
            }
            .padding(.horizontal, 15).padding(.top, 15).padding(.bottom, 12)
            Label(campaignName ?? "Кампания не выбрана", systemImage: "folder")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(campaignName ?? "Кампания не выбрана")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 17)
                .padding(.bottom, 13)
            // Both views stay mounted while switching tabs so scroll positions,
            // search and the question draft remain unchanged.
            ZStack {
                chat
                    .opacity(model.tab == .chronicle ? 0 : 1)
                    .allowsHitTesting(model.tab != .chronicle)
                    .accessibilityHidden(model.tab == .chronicle)
                history
                    .opacity(model.tab == .chronicle ? 1 : 0)
                    .allowsHitTesting(model.tab == .chronicle)
                    .accessibilityHidden(model.tab != .chronicle)
            }
            .id(model.revision)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .allowsHitTesting(!inspecting)
        .accessibilityHidden(inspecting)
        .background(surface)
        .overlay {
            if let selection = model.sourceBrowser.selection {
                GeometryReader { geometry in
                    ZStack(alignment: .bottom) {
                        Color.black.opacity(colorScheme == .dark ? 0.30 : 0.18)
                            .onTapGesture { model.dismissSource() }
                            .accessibilityHidden(true)
                        ChronicleSourceSheet(selection: selection, availableHeight: geometry.size.height,
                                             move: model.moveSource, close: { model.dismissSource() })
                            .transition(.move(edge: .bottom))
                    }
                }
                .clipped()
                .accessibilityAddTraits(.isModal)
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.20), value: inspecting)
        .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1) }
        .alert("Не удалось открыть файл", isPresented: Binding(get: { model.fileError != nil }, set: { if !$0 { model.fileError = nil } })) {
            Button("Закрыть", role: .cancel) { model.fileError = nil }
        } message: { Text(model.fileError ?? "") }
        .onChange(of: model.tab) { _, value in
            if value != .chronicler { inputFocused = false; sourceFocus = nil }
        }
        .onChange(of: inspecting) { _, open in
            if open {
                inputFocused = false
                sourceFocus = nil
            } else if restoreSourceFocus {
                restoreSourceFocus = false
                if model.tab == .chronicler { sourceFocus = model.sourceBrowser.returnedLink }
            }
        }
    }

    private var history: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Поиск по хронике", text: $model.search)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Поиск по хронике")
                if !model.search.isEmpty {
                    Button { model.search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Сбросить поиск")
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(paper, in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.15)) }
            .padding(.horizontal, 16).padding(.bottom, 13)
            .disabled(model.phase != .loaded || model.sessions.isEmpty)
            Divider()
            switch model.phase {
            case .loading: empty("Загружаем хронику…", icon: nil)
            case .unavailable(let reason):
                empty(model.scope == nil && campaignName == nil ? "Выберите кампанию" : "Папка архива недоступна",
                      detail: reason, icon: "folder") {
                    Button("Открыть настройки", action: openArchiveSettings)
                    Button("Повторить", action: refresh)
                }
            case .loaded:
                if model.sessions.isEmpty {
                    empty("Сессий пока нет", detail: "После первой сохранённой сессии здесь появится её запись.", icon: "book")
                } else if filtered.isEmpty {
                    empty("Ничего не найдено", detail: "Попробуйте другое имя, слово или дату.", icon: "magnifyingglass") {
                        Button("Сбросить поиск") { model.search = "" }
                    }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(filtered) { session in
                                entry(session, latest: session.id == model.latest?.id)
                            }
                        }
                        .padding(.horizontal, 17)
                        .padding(.bottom, 20)
                    }
                    .background(paper)
                }
            }
        }
    }

    private var filtered: [CampaignChronicle.Session] {
        let query = model.search.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? model.sessions : model.sessions.filter {
            let compact = $0.date.formatted(Date.FormatStyle(date: .numeric, time: .omitted).locale(Locale(identifier: "ru_RU")))
            return ("Сессия \($0.number) " + chronicleDate($0.date) + " " + compact + " " + $0.summary).localizedStandardContains(query)
        }
    }

    private func entry(_ session: CampaignChronicle.Session, latest: Bool) -> some View {
        HStack(alignment: .top, spacing: 11) {
            VStack(spacing: 0) {
                Circle().fill(latest ? accent : paper)
                    .overlay { Circle().strokeBorder(accent.opacity(0.65), lineWidth: 1) }
                    .frame(width: 7, height: 7)
                    .padding(.top, 4)
                Rectangle().fill(Color.primary.opacity(0.11)).frame(width: 1)
            }
            .frame(width: 7)
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(chronicleDate(session.date)).font(.system(size: 14, weight: .semibold))
                    Spacer(minLength: 3)
                    Text("Сессия \(session.number)").font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
                let status = model.analysisStatus(session, coordinator: analysis)
                let options = status.activeOptions ?? model.analysisOptions
                let incomplete = status.needsWork(options)
                if session.summary.isEmpty && !status.running {
                    if !status.attempted || !options.usesAI {
                        Text("Саммари не создано.").italic().foregroundStyle(.secondary)
                    }
                }
                if status.running || (incomplete && status.attempted && status.total > 0 && options.usesAI) {
                    SessionAnalysisStages(status: status, options: options)
                }
                if !status.running && (incomplete || session.summary.isEmpty && !options.usesAI) {
                    if !status.sourceAvailable {
                        Text("Исходная расшифровка недоступна. Проверьте папку архива.")
                            .foregroundStyle(.secondary)
                        Button("Настройки архива", action: openArchiveSettings).controlSize(.regular)
                    } else if !options.usesAI {
                        Text("Саммари и разметка реплик отключены.").foregroundStyle(.secondary)
                        Button("Настройки анализа", action: openAISettings).controlSize(.regular)
                    } else if !model.analysisProviderConfigured && (!status.needsPublication || status.needsSummary(options) || status.needsSpeech(options)) {
                        Text("Чтобы запустить анализ, выберите профиль ИИ в настройках.").foregroundStyle(.secondary)
                        Button("Настройки анализа", action: openAISettings).controlSize(.regular)
                    } else {
                        if status.attempted {
                            Text(status.message(options)).foregroundStyle(Color(hex: colorScheme == .dark ? 0xffbf6c : 0xa25408))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Button { model.startAnalysis(session) } label: {
                            Label(status.action(options), systemImage: status.attempted ? "arrow.clockwise" : "sparkles")
                        }
                        .buttonStyle(SessionAnalysisButtonStyle())
                        .disabled(!model.analysisProviderConfigured && (status.needsSummary(options) || status.needsSpeech(options)))
                    }
                }
                if !session.summary.isEmpty {
                    Text(chronicleReadable(session.summary))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button { model.openFile(session) } label: {
                    Label("Открыть полный файл", systemImage: "arrow.up.right.square")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.link)
            }
            .font(.system(size: 13.5))
            .padding(.bottom, 22)
        }
        .padding(.top, 18)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var chat: some View {
        VStack(spacing: 0) {
            Divider()
            ZStack {
                // Preserve the actual ScrollView even if a status changes during inspection.
                exchanges
                    .opacity(showExchanges ? 1 : 0)
                    .allowsHitTesting(showExchanges && !inspecting)
                    .accessibilityHidden(!showExchanges || inspecting)
                if !showExchanges {
                    if model.scope == nil || model.phase != .loaded {
                        switch model.phase {
                        case .loading: empty("Загружаем хронику…", icon: nil)
                        case .unavailable(let reason):
                            empty("Поиск недоступен", detail: reason, icon: "folder") {
                                Button("Открыть настройки", action: openArchiveSettings)
                                Button("Повторить", action: refresh)
                            }
                        case .loaded: empty("Выберите кампанию", icon: "book")
                        }
                    } else if connection.provider == nil || connection.provider?.isConfiguredForArchive != true {
                        empty("AI не настроен", detail: "Настройте AI-профиль для вопросов. Сохранённая хроника доступна без AI.", icon: "powerplug") {
                            Button("Настроить AI", action: openAISettings)
                            Button("Читать хронику") { model.tab = .chronicle }.buttonStyle(.link)
                        }
                    } else if connection.status == .checking {
                        empty("Проверяем…", detail: "Проверяем подключение к профилю поиска.", icon: nil)
                    } else if connection.status != .available {
                        empty("Нет доступа к AI", detail: "Проверьте подключение или выберите другой AI-профиль.", icon: "exclamationmark.triangle") {
                            Button("Проверить снова") { connection.retry() }
                            Button("Настройки AI", action: openAISettings).buttonStyle(.link)
                        }
                    } else if model.sessions.isEmpty {
                        empty("Хроника пока пуста", detail: "Здесь можно будет задать вопрос после сохранения первой сессии.", icon: "book")
                    } else if model.messages.isEmpty {
                        empty("Спросите по хронике", detail: "Летописец ищет ответы в сохранённых записях этой кампании.", icon: "book")
                    }
                }
            }
            composer
        }
    }

    private var showExchanges: Bool {
        !model.messages.isEmpty && (inspecting || canAsk)
    }

    private var exchanges: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Answers vary greatly in height. Measure the entire conversation so
                // the scroller and bottom anchor never rely on estimated row sizes.
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(model.messages) { message in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(message.question)
                                .font(.system(size: 14))
                                .textSelection(.enabled)
                                .padding(11)
                                .background(accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 13))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.leading, 24)
                            if let answer = message.answer {
                                answerView(answer, exchangeID: message.id)
                            } else if let error = message.error {
                                Text(error).font(.system(size: 13)).foregroundStyle(.secondary)
                                Button("Повторить запрос") { model.send(connection: connection, retry: message.id) }
                                    .disabled(!canAsk || model.asking)
                            } else {
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Ищу в хронике…").foregroundStyle(.secondary)
                                }
                                Button("Отменить", action: model.cancelQuestion)
                            }
                        }
                    }
                }
                .padding(15)
                .id("end")
            }
            // The modal overlay intercepts input. Disabling scrolling here would
            // remove the macOS scroller and reflow all the text underneath it.
            .onChange(of: model.messages.count) {
                if !inspecting { proxy.scrollTo("end", anchor: .bottom) }
            }
            .onChange(of: model.asking) {
                if !inspecting && !model.asking && model.scrollOnCompletion { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    private func answerView(_ answer: CampaignChronicle.Answer, exchangeID: UUID) -> some View {
        let sources = answer.sources
        let expanded = model.sourceBrowser.expanded.contains(exchangeID)
        let numbers = Dictionary(uniqueKeysWithValues: sources.enumerated().map { ($0.element.id, $0.offset + 1) })
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                if answer.isEmpty {
                    Text(CampaignChronicle.missingAnswer)
                } else {
                    ForEach(Array(answer.facts.enumerated()), id: \.offset) { index, fact in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(fact.text).textSelection(.enabled)
                            if !fact.sources.isEmpty {
                                ChronicleCitationLayout(spacing: 3) {
                                    ForEach(fact.sources) { source in
                                        if let number = numbers[source.id] {
                                            let link = ChronicleSourceBrowser.Link(exchangeID: exchangeID, sourceID: source.id, location: .fact(index))
                                            citationButton(number, link: link)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .font(.system(size: 14))
            .lineSpacing(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            if !sources.isEmpty {
                Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1)
                Button {
                    model.toggleSources(exchangeID)
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "books.vertical").font(.system(size: 13)).foregroundStyle(.secondary)
                        Text("Источники").font(.system(size: 13, weight: .medium))
                        Text("\(sources.count)").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Источники, \(sources.count)")
                .accessibilityValue(expanded ? "Раскрыты" : "Свёрнуты")
                if expanded {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(ChronicleSourceBrowser.groups(sources)) { group in
                            Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 1)
                            Text("Сессия \(group.id.session) · \(chronicleDate(group.id.date))")
                                .font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                                .frame(height: 32, alignment: .center)
                            ForEach(group.sources) { item in
                                let link = ChronicleSourceBrowser.Link(exchangeID: exchangeID, sourceID: item.id, location: .list)
                                Button { openSource(link) } label: {
                                    HStack(spacing: 10) {
                                        citationBadge(item.number, link: link)
                                        Text(item.source.speaker ?? "Фрагмент записи")
                                            .font(.system(size: 13)).lineLimit(1)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, 5)
                                    .frame(height: 32)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .textSelection(.disabled)
                                .pointerStyle(.default)
                                .focused($sourceFocus, equals: link)
                                .help("Открыть источник \(item.number)")
                                if item.id != group.sources.last?.id {
                                    Rectangle().fill(Color.primary.opacity(0.10)).frame(height: 0.5).padding(.leading, 32)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }
            }
        }
        .background(paper, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.10)).allowsHitTesting(false) }
    }

    private func openSource(_ link: ChronicleSourceBrowser.Link) {
        // Keep keyboard navigation without forcing a focus ring after a mouse click.
        restoreSourceFocus = NSApp.currentEvent?.type == .keyDown
        model.openSource(link)
    }

    private func citationButton(_ number: Int, link: ChronicleSourceBrowser.Link) -> some View {
        Button { openSource(link) } label: {
            citationBadge(number, link: link)
                .contentShape(Rectangle())
        }
        .buttonStyle(ChronicleCitationButtonStyle(accent: accent))
        .textSelection(.disabled)
        .pointerStyle(.default)
        .focused($sourceFocus, equals: link)
        .help("Открыть источник \(number)")
        .accessibilityLabel("Источник \(number)")
    }

    private func citationBadge(_ number: Int, link: ChronicleSourceBrowser.Link) -> some View {
        let active = model.sourceBrowser.selection?.origin.exchangeID == link.exchangeID &&
                     model.sourceBrowser.selection?.source.id == link.sourceID
        return Text("\(number)")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(active ? paper : accent)
            .frame(minWidth: 11)
            .padding(.horizontal, 5)
            .frame(height: 19)
            .background(active ? accent : accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
    }

    private var composer: some View {
        let editable = canAsk && !model.asking
        let canSend = editable && model.draft.count <= 4000 &&
            !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let focused = editable && inputFocused
        let outline = RoundedRectangle(cornerRadius: 16)
        let placeholder = "Спросить по хронике…"

        return HStack(alignment: .bottom, spacing: 8) {
            TextField(placeholder, text: $model.draft, prompt: Text(placeholder).foregroundColor(.secondary), axis: .vertical)
                .font(.system(size: 14.5))
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .tint(accent)
                .focused($inputFocused)
                .onKeyPress(keys: [.return]) { press in
                    if press.modifiers.contains(.shift) {
                        NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                        return .handled
                    }
                    if canSend { model.send(connection: connection) }
                    return .handled
                }
                .padding(.vertical, 5)
                .frame(minHeight: 28)
                .disabled(!editable)
            Button { model.send(connection: connection) } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(ChroniclerSendStyle(accent: accent))
            .disabled(!canSend)
            .help("Отправить")
            .accessibilityLabel("Отправить")
        }
        .padding(.leading, 12)
        .padding([.vertical, .trailing], 8)
        .background {
            outline.fill(paper)
                .onTapGesture { if editable { inputFocused = true } }
        }
        .overlay {
            outline.strokeBorder(focused ? accent : Color.primary.opacity(0.32))
                .background {
                    if focused { outline.stroke(accent.opacity(0.18), lineWidth: 4) }
                }
                .allowsHitTesting(false)
        }
        .padding(.horizontal, 13)
        .padding(.top, 6)
        .padding(.bottom, 14)
    }

    private func empty(_ title: String, detail: String = "", icon: String?) -> some View {
        empty(title, detail: detail, icon: icon) { EmptyView() }
    }

    private func empty<Actions: View>(_ title: String, detail: String = "", icon: String?,
                                      @ViewBuilder actions: () -> Actions) -> some View {
        VStack(spacing: 11) {
            if let icon {
                Image(systemName: icon).font(.system(size: 24))
                    .foregroundStyle(accent)
                    .frame(width: 48, height: 48)
                    .background(accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 15))
            } else { ProgressView().controlSize(.small) }
            Text(title).font(.system(size: 16, weight: .semibold)).multilineTextAlignment(.center)
            if !detail.isEmpty {
                Text(detail).font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            actions()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ChroniclerSendStyle: ButtonStyle {
    let accent: Color
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let ink = scheme == .dark ? Color(hex: 0x174d38) : Color.white
        configuration.label
            .foregroundStyle(enabled ? ink : Color.secondary)
            .background(enabled ? accent : Color.primary.opacity(0.10), in: Circle())
            .contentShape(Circle())
            .opacity(enabled && configuration.isPressed ? 0.72 : enabled && hovered ? 0.88 : 1)
            .onHover { hovered = $0 }
    }
}

func chronicleDate(_ date: Date) -> String {
    date.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(Locale(identifier: "ru_RU")))
}

/// Display the saved text without loading attachments, embeds or external URLs.
func chronicleReadable(_ text: String) -> String {
    text.components(separatedBy: .newlines).map { raw in
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("### ") { return String(line.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces) }
        if line.hasPrefix("- ") { return "• " + String(line.dropFirst(2)).replacingOccurrences(of: "**", with: "") }
        return line.replacingOccurrences(of: "**", with: "")
    }.joined(separator: "\n")
}
