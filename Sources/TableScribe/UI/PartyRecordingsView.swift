import AppKit

final class PartyRecordingsView: NSView, NSSearchFieldDelegate {
    private lazy var search = SettingsDataTable.searchField("Поиск по названию или дате", delegate: self)
    private let grid = SettingsDataTable("Записи сессий", columns: [
        .init(id: "party", title: "Запись", width: 270),
        .init(id: "duration", title: "Длительность", width: 101, fixed: true)
    ], rowHeight: 44, height: 290, empty: "Записей пока нет")
    private let label = SettingsText.rowTitle("Выберите запись сессии.")
    private let details = SettingsText.footnote("", width: 330)
    private let transcript = NSTextView.scrollableTextView()
    private let status = SettingsText.footnote("")
    private let analyze = NSButton(title: "Повторный анализ", target: nil, action: nil)
    private var archiveObserver: NSObjectProtocol?
    private var recordings: [PartyRecording] = []
    private var items: [PartyRecording] = []
    private var empty = "Записей пока нет."
    private var root: URL?
    private var reloading = false
    private var comparison: PartyComparisonWindow?

    var isBusy: Bool { comparison != nil }

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        build()
        archiveObserver = NotificationCenter.default.addObserver(forName: HistoryStore.archiveDidFinish, object: nil, queue: .main) {
            [weak self] _ in self?.showSelection()
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let archiveObserver { NotificationCenter.default.removeObserver(archiveObserver) }
    }

    private var selected: PartyRecording? {
        let index = grid.table.selectedRow
        return items.indices.contains(index) ? items[index] : nil
    }

    func reload() {
        root = PartyRecordings.folder
        recordings = []
        status.stringValue = ""
        empty = "Записей пока нет."
        if let root {
            do { recordings = try PartyRecordings.list(in: root) }
            catch {
                empty = "Папка записей недоступна"
                status.stringValue = error.localizedDescription
            }
        } else {
            empty = "Папка записей сессий не выбрана"
        }
        renderRows()
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSSearchField === search { renderRows() }
    }

    private func renderRows() {
        let id = selected?.id
        items = recordings.filter {
            SettingsDataTable.matches(search.stringValue, in: title(for: $0), $0.date.formatted(.iso8601))
        }
        reloading = true
        grid.showRows(items.map { party in
            [SettingsDataTable.padded(SettingsDataTable.label(title(for: party))),
             SettingsDataTable.padded(SettingsDataTable.label(duration(for: party), alignment: .right))]
        })
        grid.showCount(recordings.count, visible: items.count, empty: recordings.isEmpty ? empty : "Совпадений не найдено.")
        if !items.isEmpty {
            let index = id.flatMap { old in items.firstIndex { $0.id == old } } ?? 0
            grid.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        reloading = false
        showSelection()
    }

    func dismissComparison() { comparison?.dismiss() }

    private func build() {
        grid.onSelectionChanged = { [weak self] in
            guard let self, !reloading else { return }
            showSelection()
        }
        let card = SettingsCard()
        label.lineBreakMode = .byTruncatingTail
        details.maximumNumberOfLines = 0
        let heading = NSStackView(views: [label, details])
        heading.orientation = .vertical
        heading.alignment = .leading
        heading.spacing = 5
        card.addRow(SettingsContentRow(heading, verticalInset: 10))

        if let text = transcript.documentView as? NSTextView {
            text.isEditable = false
            text.isSelectable = true
            text.font = .systemFont(ofSize: 13)
            text.textContainerInset = NSSize(width: 9, height: 8)
            text.setAccessibilityLabel("Последнее распознавание")
        }
        transcript.heightAnchor.constraint(equalToConstant: 235).isActive = true
        card.addRow(transcript)

        analyze.bezelStyle = .rounded
        analyze.target = self
        analyze.action = #selector(beginAnalysis)
        let footer = NSStackView(views: [NSView(), analyze])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        card.addRow(SettingsContentRow(footer, verticalInset: 8))
        let detail = SettingsSection(title: "Последнее распознавание", card: card)
        let columns = NSStackView(views: [SettingsDataTable.section(search, grid: grid), detail])
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.distribution = .fillEqually
        columns.spacing = 16

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.addArrangedFullWidth(columns)
        stack.addArrangedFullWidth(status)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private var archiveFolder: URL? {
        SettingsStore.load().historyArchiveFolder.flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true)
        }
    }

    private func showSelection() {
        let text = transcript.documentView as? NSTextView
        guard let party = selected else {
            label.stringValue = "Выберите запись сессии."
            details.stringValue = ""
            text?.string = ""
            analyze.isEnabled = false
            return
        }
        label.stringValue = title(for: party)
        details.stringValue = "ID сессии " + party.id.uuidString
        analyze.isEnabled = !isBusy
        do {
            let note = try archiveFolder.flatMap { try PartyNote.load(for: party, from: $0) }
            text?.string = note?.text ?? "Нет результатов анализа"
            details.toolTip = note?.url.path
        } catch {
            text?.string = "Не удалось открыть результат анализа.\n" + error.localizedDescription
            details.toolTip = nil
        }
        text?.scrollRangeToVisible(NSRange(location: 0, length: 0))
    }

    @objc private func beginAnalysis() {
        guard !isBusy, let party = selected, let root, let window else { return }
        let folder = archiveFolder
        let note: Result<PartyNote?, Error> = Result { try folder.flatMap { try PartyNote.load(for: party, from: $0) } }
        let panel = PartyComparisonWindow(party: party, title: title(for: party) + " · " + duration(for: party),
                                          audio: party.audio(in: root), folder: folder, original: note)
        comparison = panel
        analyze.isEnabled = false
        panel.present(on: window) { [weak self] saved in
            guard let self else { return }
            comparison = nil
            showSelection()
            if saved { status.stringValue = "Новый результат сохранён в архиве Markdown." }
        }
    }

    private func title(for party: PartyRecording) -> String {
        "Сессия · " + party.date.formatted(.dateTime.day().month(.wide).hour().minute())
    }

    private func duration(for party: PartyRecording) -> String {
        let seconds = party.frames / 16_000
        let hours = seconds / 3_600
        if hours > 0 { return String(format: "%02llu:%02llu:%02llu", hours, (seconds / 60) % 60, seconds % 60) }
        return String(format: "%02llu:%02llu", seconds / 60, seconds % 60)
    }
}

private final class PartyComparisonWindow: NSWindowController, NSWindowDelegate {
    private let party: PartyRecording
    private let audio: URL
    private let folder: URL?
    private let original: Result<PartyNote?, Error>
    private let analyzer = PartyReanalysis()
    private var draft: HistoryEntry?
    private let newText = NSTextView.scrollableTextView()
    private let progress = NSProgressIndicator()
    private let hint = SettingsText.footnote("")
    private let save = NSButton(title: "Сохранить новое", target: nil, action: nil)

    init(party: PartyRecording, title: String, audio: URL, folder: URL?, original: Result<PartyNote?, Error>) {
        self.party = party
        self.audio = audio
        self.folder = folder
        self.original = original
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 930, height: 450),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = "Повторный анализ"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        build(subtitle: title)
    }

    required init?(coder: NSCoder) { fatalError() }

    func present(on parent: NSWindow, completion: @escaping (Bool) -> Void) {
        guard let window else { return }
        parent.beginSheet(window) { [weak self] response in
            self?.analyzer.cancel()
            completion(response == .OK)
        }
        progress.startAnimation(nil)
        hint.stringValue = "Распознаём запись сессии."
        do {
            try analyzer.start(party, audio: audio) { [weak self] outcome in
                self?.show(outcome)
            }
        } catch {
            show(.failure(error))
        }
    }

    @objc func dismiss() {
        analyzer.cancel()
        if let window { window.sheetParent?.endSheet(window, returnCode: .cancel) }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { dismiss(); return false }

    private func build(subtitle: String) {
        let archived = NSTextView.scrollableTextView()
        let archivedText: String
        let archiveSource: String
        switch original {
        case .success(let note):
            archivedText = note?.text ?? "Нет результатов анализа"
            archiveSource = note == nil ? "Файл Markdown не найден" : "Из файла Markdown"
        case .failure(let error):
            archivedText = error.localizedDescription
            archiveSource = "Архив недоступен"
        }
        let columns = NSStackView(views: [
            column(title: "Историческое распознавание", hint: archiveSource, scroll: archived, value: archivedText),
            column(title: "Новое распознавание", hint: "Результат анализа", scroll: newText, value: "Распознаём запись…")
        ])
        columns.orientation = .horizontal
        columns.alignment = .top
        columns.distribution = .fillEqually
        columns.spacing = 12
        progress.style = .bar
        progress.maxValue = 1
        progress.isIndeterminate = true
        progress.setAccessibilityLabel("Прогресс повторного анализа")
        let keep = NSButton(title: "Оставить текущее", target: self, action: #selector(dismiss))
        keep.keyEquivalent = "\u{1b}"
        save.target = self
        save.action = #selector(publish)
        save.isEnabled = false
        let buttons = NSStackView(views: [NSView(), keep, save])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        for row in [SettingsText.pageTitle("Повторный анализ"), SettingsText.pageSubtitle(subtitle),
                    columns, progress, hint, buttons] {
            stack.addArrangedFullWidth(row)
        }
        let content = window!.contentView!
        content.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16)
        ])
    }

    private func column(title: String, hint: String, scroll: NSScrollView, value: String) -> NSView {
        let detail = SettingsCard()
        detail.addRow(SettingsContentRow(SettingsText.footnote(hint), verticalInset: 8))
        let text = scroll.documentView as? NSTextView
        text?.isEditable = false
        text?.isSelectable = true
        text?.font = .systemFont(ofSize: 13)
        text?.textContainerInset = NSSize(width: 9, height: 8)
        text?.string = value
        text?.setAccessibilityLabel(title)
        scroll.heightAnchor.constraint(equalToConstant: 245).isActive = true
        detail.addRow(scroll)
        return SettingsSection(title: title, card: detail)
    }

    private func show(_ outcome: Result<HistoryEntry, Error>) {
        progress.stopAnimation(nil)
        progress.isHidden = true
        let text = newText.documentView as? NSTextView
        switch outcome {
        case .success(let draft):
            self.draft = draft
            text?.string = draft.displayText
            if folder == nil {
                hint.stringValue = "Выберите папку Markdown в разделе «Основные → Архив Markdown», чтобы сохранить результат."
            } else if case .success(let note) = original {
                hint.stringValue = note == nil ? "Сохранение создаст Markdown-файл с тем же ID сессии."
                    : "Сохранение заменит результаты в связанном Markdown-файле."
                save.isEnabled = true
            } else {
                hint.stringValue = "Для сохранения откройте доступ к архиву и повторите сравнение."
            }
        case .failure(let error):
            text?.string = "Не удалось завершить анализ."
            hint.stringValue = error.localizedDescription
        }
    }

    @objc private func publish() {
        guard let folder, let draft, let window, case .success(let note) = original else { return }
        let settings = SettingsStore.load()
        guard settings.historyArchiveFolder == folder.path else {
            hint.stringValue = PartyAnalysisError.archiveConflict.localizedDescription
            return
        }
        save.isEnabled = false
        MarkdownArchiveAnalysis.prepare(draft, settings: settings) { [weak self, weak window] content in
            guard let self, let window, let parent = window.sheetParent else { return }
            do {
                guard SettingsStore.load().historyArchiveFolder == folder.path else { throw PartyAnalysisError.archiveConflict }
                try HistoryStore.shared.performArchiveEdit {
                    try PartyNote.publish(entry: draft, party: self.party, folder: folder, original: note, content: content)
                }
                HistoryStore.shared.replaceExisting(draft)
                parent.endSheet(window, returnCode: .OK)
            } catch {
                hint.stringValue = error.localizedDescription
                save.isEnabled = true
            }
        }
    }
}
