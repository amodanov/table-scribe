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
    struct Exchange: Identifiable {
        let id = UUID()
        let question: String
        var answer: CampaignChronicle.Answer?
        var error: String?
    }

    @Published private(set) var scope: CampaignChronicle.Scope?
    @Published private(set) var sessions: [CampaignChronicle.Session] = []
    @Published private(set) var phase: ArchivePhase = .loading
    @Published var draft = ""
    @Published var search = ""
    @Published var collapsed = false
    @Published var tab: Tab?
    @Published var source: CampaignChronicle.Source?
    @Published private(set) var messages: [Exchange] = []
    @Published private(set) var asking = false
    @Published var fileError: String?
    @Published private(set) var revision = UUID()
    private var archiveTask: Task<Void, Never>?
    private var questionTask: Task<Void, Never>?
    private var requestID = UUID()

    var latest: CampaignChronicle.Session? { sessions.first }

    func refresh(campaign: Campaign?, catalog: CampaignCatalog, force: Bool = false) {
        let settings = SettingsStore.loadSaved()
        let next: CampaignChronicle.Scope
        do {
            next = try CampaignChronicle.Scope(campaign: campaign, catalog: catalog, archive: settings?.historyArchiveFolder)
        } catch {
            if scope != nil { reset() }
            scope = nil
            sessions = []
            phase = .unavailable(error.localizedDescription)
            return
        }
        let changed = next != scope
        guard changed || force else { return }
        if changed { reset() }
        scope = next
        archiveTask?.cancel()
        phase = .loading
        let read = Task.detached(priority: .utility) { try CampaignChronicle.load(next) }
        archiveTask = Task { [weak self] in
            do {
                let found = try await withTaskCancellationHandler(operation: { try await read.value }, onCancel: { read.cancel() })
                guard let self, !Task.isCancelled, self.scope == next else { return }
                self.sessions = found
                self.phase = .loaded
            } catch {
                guard let self, !Task.isCancelled, self.scope == next else { return }
                self.cancelQuestion()
                self.sessions = []
                self.phase = .unavailable(error.localizedDescription)
            }
        }
    }

    private func reset() {
        archiveTask?.cancel()
        cancelQuestion()
        messages = []
        draft = ""
        search = ""
        source = nil
        collapsed = false
        sessions = []
        fileError = nil
        revision = UUID()
    }

    func cancelQuestion() {
        requestID = UUID()
        questionTask?.cancel()
        questionTask = nil
        if asking, let last = messages.last, last.answer == nil, last.error == nil {
            if draft.isEmpty { draft = last.question }
            messages.removeLast()
        }
        asking = false
    }

    func send(connection: AIProviderConnection) {
        guard !asking, let scope, phase == .loaded, !sessions.isEmpty,
              let provider = connection.provider, provider.isConfiguredForArchive,
              connection.status == .available,
              SettingsStore.loadSaved()?.archiveProvider == provider else { return }
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, question.count <= 4000 else { return }
        let revision = connection.revision
        draft = ""
        source = nil
        let exchange = Exchange(question: question)
        messages.append(exchange)
        asking = true
        let id = UUID()
        requestID = id
        questionTask = Task { [weak self] in
            do {
                // Reload just before each question so edits in Obsidian are visible.
                let read = Task.detached(priority: .utility) { try CampaignChronicle.load(scope) }
                let loaded = try await withTaskCancellationHandler(operation: { try await read.value }, onCancel: { read.cancel() })
                guard let self, !Task.isCancelled, self.requestID == id, self.scope == scope else { return }
                self.sessions = loaded
                let answer = try await CampaignChronicle.answer(question: question, scope: scope, sessions: loaded) { payload in
                    try Task.checkCancellation()
                    // Revalidate on every batch and discard a delayed response
                    // after switching a campaign, archive, or AI profile.
                    guard self.requestID == id, self.scope == scope,
                          connection.revision == revision, connection.status == .available,
                          SettingsStore.loadSaved()?.archiveProvider == provider,
                          self.scopeStillCurrent(scope) else { throw CancellationError() }
                    return try await AIClient.generateChronicle(provider: provider, text: payload)
                }
                guard !Task.isCancelled, self.requestID == id, self.scope == scope else { return }
                guard connection.revision == revision, connection.status == .available,
                      SettingsStore.loadSaved()?.archiveProvider == provider,
                      self.scopeStillCurrent(scope) else {
                    self.cancelQuestion()
                    return
                }
                if let index = self.messages.firstIndex(where: { $0.id == exchange.id }) {
                    self.messages[index].answer = answer
                }
                self.asking = false
            } catch {
                guard let self, !Task.isCancelled, self.requestID == id else { return }
                if error is CancellationError {
                    self.cancelQuestion()
                    return
                }
                if let index = self.messages.firstIndex(where: { $0.id == exchange.id }) {
                    self.messages[index].error = "Не удалось получить подтверждённый ответ. Попробуйте ещё раз."
                }
                self.asking = false
            }
        }
    }

    func retry(_ question: String, connection: AIProviderConnection) {
        guard !asking else { return }
        draft = question
        send(connection: connection)
    }

    private func scopeStillCurrent(_ scope: CampaignChronicle.Scope) -> Bool {
        guard let current = try? CampaignChronicle.Scope(campaign: Campaign(id: scope.campaignID, name: scope.name),
                          catalog: CampaignCatalog.load(), archive: SettingsStore.loadSaved()?.historyArchiveFolder) else { return false }
        return current == scope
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
    @ObservedObject var connection: AIProviderConnection
    let campaignName: String?
    let openAISettings: () -> Void
    let openArchiveSettings: () -> Void
    let refresh: () -> Void
    let close: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var inputFocused: Bool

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
        .background(surface)
        .overlay(alignment: .leading) { Rectangle().fill(Color.primary.opacity(0.10)).frame(width: 1) }
        .alert("Не удалось открыть файл", isPresented: Binding(get: { model.fileError != nil }, set: { if !$0 { model.fileError = nil } })) {
            Button("Закрыть", role: .cancel) { model.fileError = nil }
        } message: { Text(model.fileError ?? "") }
        .onChange(of: model.tab) { _, value in
            if value != .chronicler { inputFocused = false }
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
                if session.summary.isEmpty {
                    Text("Саммари не создано.").italic().foregroundStyle(.secondary)
                } else {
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
            if let source = model.source {
                sourceView(source)
            } else {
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
                    empty("Проверяем…", detail: "Проверяем подключение к AI-профилю сессии.", icon: nil)
                } else if connection.status != .available {
                    empty("Нет доступа к AI", detail: "Проверьте подключение или выберите другой AI-профиль.", icon: "exclamationmark.triangle") {
                        Button("Проверить снова") { connection.retry() }
                        Button("Настройки AI", action: openAISettings).buttonStyle(.link)
                    }
                } else if model.sessions.isEmpty {
                    empty("Хроника пока пуста", detail: "Здесь можно будет задать вопрос после сохранения первой сессии.", icon: "book")
                } else if model.messages.isEmpty {
                    empty("Спросите по хронике", detail: "Летописец ищет ответы в сохранённых записях этой кампании.", icon: "book")
                } else {
                    exchanges
                }
                composer
            }
        }
    }

    private var exchanges: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(model.messages) { message in
                        VStack(alignment: .leading, spacing: 14) {
                            Text(message.question)
                                .font(.system(size: 14))
                                .textSelection(.enabled)
                                .padding(11)
                                .background(accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 13))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                                .padding(.leading, 24)
                            if let answer = message.answer {
                                answerView(answer)
                            } else if let error = message.error {
                                Text(error).font(.system(size: 13)).foregroundStyle(.secondary)
                                Button("Повторить запрос") { model.retry(message.question, connection: connection) }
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
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(15)
            }
            .onChange(of: model.messages.count) { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: model.asking) { if !model.asking { proxy.scrollTo("end", anchor: .bottom) } }
        }
    }

    private func answerView(_ answer: CampaignChronicle.Answer) -> some View {
        let sources = answer.sources
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                if answer.isEmpty {
                    Text(CampaignChronicle.missingAnswer)
                } else {
                    ForEach(Array(answer.facts.enumerated()), id: \.offset) { _, fact in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(fact.text).textSelection(.enabled)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 28, maximum: 42), spacing: 4)], alignment: .leading, spacing: 4) {
                                ForEach(fact.sources) { source in
                                    Button {
                                        model.source = source
                                    } label: {
                                        Text("\((sources.firstIndex(of: source) ?? 0) + 1)")
                                            .font(.system(size: 10, weight: .semibold))
                                            .padding(.horizontal, 5).padding(.vertical, 2)
                                            .background(accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(accent)
                                    .help("Открыть источник")
                                }
                            }
                        }
                    }
                }
            }
            .font(.system(size: 14))
            .lineSpacing(2)
            .padding(12)
            .background(paper, in: RoundedRectangle(cornerRadius: 13))
            .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.10)) }
            if !sources.isEmpty {
                Text("Источники").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                ForEach(Array(sources.enumerated()), id: \.element.id) { index, source in
                    Button { model.source = source } label: {
                        HStack(spacing: 9) {
                            Text("\(index + 1)").font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(accent).frame(width: 22, height: 24)
                                .background(accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Сессия \(source.session) · \(chronicleDate(source.date))")
                                    .font(.system(size: 12, weight: .semibold))
                                Text(source.speaker ?? "Фрагмент записи")
                                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        .padding(9)
                        .background(paper, in: RoundedRectangle(cornerRadius: 10))
                        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.10)) }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func sourceView(_ source: CampaignChronicle.Source) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { model.source = nil } label: { Label("К ответу", systemImage: "chevron.left") }
                .buttonStyle(.link)
                .foregroundStyle(accent)
            Text("Сессия \(source.session) · \(chronicleDate(source.date))")
                .font(.headline)
            if let speaker = source.speaker { Text(speaker).font(.callout).foregroundStyle(.secondary) }
            ScrollView {
                Text(source.text)
                    .font(.system(size: 14)).lineSpacing(4).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField("Спросить по хронике…", text: $model.draft, axis: .vertical)
                .font(.system(size: 14))
                .textFieldStyle(.plain).lineLimit(1...4)
                .focused($inputFocused)
                .onKeyPress(keys: [.return]) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    if canAsk, !model.asking { model.send(connection: connection) }
                    return .handled
                }
                .padding(.vertical, 5)
                .disabled(!canAsk || model.asking)
            Button { model.send(connection: connection) } label: {
                Image(systemName: "arrow.up").font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 28, height: 28)
                    .background(Color(hex: 0x387457), in: RoundedRectangle(cornerRadius: 9))
            }
            .buttonStyle(.plain)
            .disabled(!canAsk || model.asking || model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.draft.count > 4000)
            .help("Отправить")
            .accessibilityLabel("Отправить")
        }
        .padding(7)
        .background(paper, in: RoundedRectangle(cornerRadius: 13))
        .overlay { RoundedRectangle(cornerRadius: 13).strokeBorder(inputFocused ? Color.accentColor : Color.primary.opacity(0.18)) }
        .padding(.horizontal, 13)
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
