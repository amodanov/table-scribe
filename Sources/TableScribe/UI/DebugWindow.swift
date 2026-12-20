import AppKit

final class DebugWindow: NSWindowController, NSWindowDelegate {
    private let sidebar = SettingsSidebar(sections: [
        ("РАСШИРЕННЫЕ НАСТРОЙКИ", [("settings", "Настройки сессии", "gearshape", .systemBlue)]),
        ("СЭМПЛЫ", [
            ("sample", "Запись нового сэмпла", "record.circle", .systemBlue),
            ("parties", "Записи сессий", "list.bullet.rectangle", .systemBlue)
        ]),
        ("AI", [("prompts", "Промпты", "text.alignleft", .systemPurple),
                ("chronicle", "Летописец", "text.magnifyingglass", .systemPurple)])
    ])
    private let title = SettingsText.pageTitle("")
    private let subtitle = SettingsText.pageSubtitle("")
    private let body = NSStackView()
    private let pageHost = NSView()
    private let audioPath = SettingsText.rowSubtitle("", width: 425)
    private let markdownPath = SettingsText.rowSubtitle("", width: 425)
    private let sample: AudioSampleView
    private let parties: PartyRecordingsView
    private lazy var prompts = DebugPromptsView()
    private var promptsBottom: NSLayoutConstraint!
    private var pages: [String: NSView] = [:]
    private var tab = "parties"

    var isBusy: Bool { sample.isBusy || parties.isBusy }

    init(microphone: @escaping () -> (String, String)) {
        sample = AudioSampleView(microphone: microphone)
        parties = PartyRecordingsView()
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 650),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = "TableScribe · Окно отладки"
        panel.isReleasedWhenClosed = false
        panel.contentMinSize = NSSize(width: 1020, height: 560)
        panel.backgroundColor = SettingsStyle.pageBackground
        panel.center()
        panel.delegate = self
        panel.setFrameAutosaveName("TableScribeDebugWindow")
        build()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        select(tab)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        parties.dismissComparison()
        sample.stopIfRecording()
        return true
    }

    private func build() {
        let content = window!.contentView!
        body.orientation = .vertical
        body.alignment = .leading
        body.spacing = 8
        body.addArrangedFullWidth(title)
        body.addArrangedFullWidth(subtitle)
        body.setCustomSpacing(18, after: subtitle)
        body.addArrangedFullWidth(pageHost)
        title.setContentHuggingPriority(.required, for: .vertical)
        subtitle.setContentHuggingPriority(.required, for: .vertical)
        promptsBottom = body.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)
        for view in [sidebar, body] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: content.topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 218),
            body.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 25),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -25),
            body.topAnchor.constraint(equalTo: content.topAnchor, constant: 22),
            body.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20)
        ])

        sidebar.onSelect = { [weak self] id in self?.select(id) }
        pages["settings"] = makeSettings()
        pages["sample"] = sample
        pages["parties"] = parties
        pages["prompts"] = prompts
        pages["chronicle"] = DebugChronicleView(diagnostics: .shared)
        select(tab)
    }

    private func select(_ id: String) {
        guard let page = pages[id] else { return }
        tab = id
        sidebar.select(id)
        promptsBottom.isActive = id == "prompts"
        switch id {
        case "settings":
            title.stringValue = "Настройки сессии"
            subtitle.stringValue = "Укажите папку прежних локальных записей для повторного распознавания."
            refreshSettings()
        case "sample":
            title.stringValue = "Запись нового сэмпла"
            subtitle.stringValue = "Запишите до 60 секунд голоса для проверки индикации микрофона."
        case "chronicle":
            title.stringValue = "Летописец"
            subtitle.stringValue = "Последний поиск по хронике. Вопрос, реплики и ответ здесь не сохраняются."
        case "prompts":
            title.stringValue = "Промпты"
            subtitle.stringValue = "Инструкции, которые TableScribe передаёт моделям. Только для чтения."
            prompts.refreshDictionary()
        default:
            title.stringValue = "Записи сессий"
            subtitle.stringValue = "Выберите запись, чтобы посмотреть результат или запустить повторный анализ."
            parties.reload()
        }
        if page.superview === pageHost { return }
        pageHost.subviews.forEach { $0.removeFromSuperview() }
        page.translatesAutoresizingMaskIntoConstraints = false
        pageHost.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: pageHost.topAnchor),
            page.leadingAnchor.constraint(equalTo: pageHost.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: pageHost.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: pageHost.bottomAnchor)
        ])
    }

    private func makeSettings() -> NSView {
        let card = SettingsCard()
        let choose = SettingsText.secondaryButton("Выбрать папку…", target: self, action: #selector(choosePartyFolder))
        audioPath.lineBreakMode = .byTruncatingMiddle
        markdownPath.lineBreakMode = .byTruncatingMiddle
        card.addRow(SettingsRow(title: "Папка записей сессий", subtitleView: audioPath,
                                trailing: [choose], subtitleWidth: 425))
        card.addRow(SettingsRow(title: "Папка архива Markdown", subtitleView: markdownPath,
                                trailing: [SettingsText.rowSubtitle("Основные → Архив Markdown", width: 210)],
                                subtitleWidth: 425))
        card.addRow(SettingsRow(title: "Лог и данные",
                                subtitle: "Файлы состояния и журнал работы TableScribe.",
                                trailing: [
                                    SettingsText.linkButton("Открыть лог", target: self, action: #selector(openLog)),
                                    SettingsText.linkButton("Папка данных", target: self, action: #selector(openData))
                                ]))
        return card
    }

    @objc private func openLog() {
        let log = FileManager.default.fileExists(atPath: Log.url.path) ? Log.url : Paths.log
        NSWorkspace.shared.open(log)
    }

    @objc private func openData() {
        NSWorkspace.shared.open(Paths.support)
    }

    private func refreshSettings() {
        let folder = PartyRecordings.folder
        audioPath.stringValue = folder?.path ?? "Папка не выбрана"
        audioPath.toolTip = folder?.path
        let markdown = SettingsStore.load().historyArchiveFolder
        markdownPath.stringValue = markdown ?? "Папка Markdown не выбрана"
        markdownPath.toolTip = markdown
    }

    @objc private func choosePartyFolder() {
        guard let window else { return }
        let picker = NSOpenPanel()
        picker.title = "Папка записей сессий"
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.directoryURL = PartyRecordings.folder
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let folder = picker.url else { return }
            PartyRecordings.folder = folder.standardizedFileURL
            self?.refreshSettings()
        }
    }
}
