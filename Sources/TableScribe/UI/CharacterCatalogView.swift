import AppKit

final class CharacterCatalogView: NSView, NSSearchFieldDelegate {
    enum Page {
        case characters, associations

        var title: String {
            switch self {
            case .characters: return "Список персонажей"
            case .associations: return "Ассоциации P2C"
            }
        }
    }

    private let page: Page
    private let store: CharacterStore
    private lazy var search = SettingsDataTable.searchField(
        page == .characters ? "Поиск по имени" : "Поиск по нику или персонажу", delegate: self)
    private let feedback = SettingsText.footnote("")
    private var observer: NSObjectProtocol?
    private lazy var add = SettingsText.secondaryButton(
        page == .characters ? "Добавить персонажа" : "Добавить группу", target: self, action: #selector(addRow))
    private lazy var clear = SettingsText.destructiveButton(
        page == .characters ? "Очистить список персонажей" : "Очистить список ассоциаций",
        target: self, action: #selector(confirmClear))
    private lazy var grid = SettingsDataTable(page.title, columns: columns, height: 410, actions: [clear])

    private var columns: [SettingsDataTable.Column] {
        let name = SettingsDataTable.Column(id: "character", title: "Персонаж", width: 290)
        let actions = SettingsDataTable.Column(id: "actions", title: "Действия", width: 95, fixed: true)
        switch page {
        case .characters: return [name, actions]
        case .associations: return [.init(id: "players", title: "Игрок", width: 300), name, actions]
        }
    }

    init(_ page: Page, store: CharacterStore = .shared) {
        self.page = page
        self.store = store
        super.init(frame: .zero)
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.addArrangedFullWidth(SettingsDataTable.toolbar(search, actions: [add]))
        content.addArrangedFullWidth(grid)
        content.addArrangedFullWidth(feedback)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        feedback.textColor = .systemRed
        observer = NotificationCenter.default.addObserver(forName: CharacterStore.didChange, object: store, queue: .main) { [weak self] _ in
            self?.reload()
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func controlTextDidChange(_ obj: Notification) { reload() }

    private func reload() {
        let query = CharacterStore.trim(search.stringValue)
        let rows: [[NSView]]
        let heights: [CGFloat]
        let total: Int
        let empty: String
        switch page {
        case .characters:
            let characters = store.characters.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
            rows = characters.map { character in
                [SettingsDataTable.padded(SettingsDataTable.label(character.name)),
                 rowActions(for: character.id, title: character.name)]
            }
            heights = []
            total = store.characters.count
            empty = "Добавьте первого персонажа."
        case .associations:
            let groups = store.groups.filter { group in
                query.isEmpty || group.title.localizedCaseInsensitiveContains(query)
                    || store.characters(in: group).contains { $0.name.localizedCaseInsensitiveContains(query) }
            }
            let names = groups.map { store.characters(in: $0).map(\.name) }
            rows = zip(groups, names).map { group, names in
                let characters = NSStackView(views: names.isEmpty
                    ? [SettingsDataTable.label("Нет персонажей", secondary: true)]
                    : names.map { SettingsDataTable.label($0) })
                characters.orientation = .vertical
                characters.alignment = .width
                characters.spacing = 2
                return [SettingsDataTable.padded(SettingsDataTable.label(group.title)),
                        SettingsDataTable.padded(characters), rowActions(for: group.id, title: group.title)]
            }
            heights = names.map { max(36, CGFloat($0.count) * 19 + 10) }
            total = store.groups.count
            empty = "Добавьте группу никнеймов и персонажей."
        }
        grid.showRows(rows, heights: heights)
        grid.showCount(total, visible: rows.count, empty: total == 0 ? empty : "Совпадений не найдено.")
        clear.isEnabled = total > 0 && store.loadError == nil
        add.isEnabled = store.loadError == nil && (page == .characters || !store.characters.isEmpty)
        add.toolTip = page == .associations && store.characters.isEmpty ? "Сначала добавьте персонажа" : nil
        showError(store.loadError)
    }

    private func rowActions(for id: UUID, title: String) -> NSView {
        let edit = SettingsDataTable.iconButton("pencil", "Редактировать «\(title)»", target: self, action: #selector(editRow))
        let delete = SettingsDataTable.iconButton("trash", "Удалить «\(title)»", target: self, action: #selector(confirmDelete))
        for button in [edit, delete] { button.identifier = NSUserInterfaceItemIdentifier(id.uuidString) }
        let buttons = NSStackView(views: [edit, delete])
        buttons.alignment = .centerY
        buttons.spacing = 4
        return SettingsDataTable.padded(buttons, layout: .leading)
    }

    private func showError(_ error: Error?) {
        feedback.stringValue = error?.localizedDescription ?? ""
        feedback.isHidden = error == nil
    }

    @objc private func addRow() {
        switch page {
        case .characters: editCharacter(nil)
        case .associations: editGroup(nil)
        }
    }

    @objc private func editRow(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue, let id = UUID(uuidString: key) else { return }
        switch page {
        case .characters:
            if let character = store.characters.first(where: { $0.id == id }) { editCharacter(character) }
        case .associations:
            if let group = store.groups.first(where: { $0.id == id }) { editGroup(group) }
        }
    }

    private func editCharacter(_ original: GameCharacter?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = original == nil ? "Новый персонаж" : "Редактировать персонажа"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 330, height: 24))
        field.stringValue = original?.name ?? ""
        field.placeholderString = "Имя персонажа"
        field.setAccessibilityLabel("Имя персонажа")
        alert.accessoryView = field
        edit(alert, on: window, focus: field) {
            try self.store.saveCharacter(id: original?.id, name: field.stringValue)
        }
    }

    private func editGroup(_ original: PlayerCharacterGroup?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = original == nil ? "Новая группа P2C" : "Редактировать группу P2C"
        alert.informativeText = "Все никнеймы группы связаны со всеми выбранными персонажами."
        let nicknameScroll = NSTextView.scrollableTextView()
        let nicknames = nicknameScroll.documentView as! NSTextView
        nicknames.isRichText = false
        nicknames.font = .systemFont(ofSize: 13)
        nicknames.textContainerInset = NSSize(width: 6, height: 5)
        nicknames.string = original?.nicknames.joined(separator: "\n") ?? ""
        nicknames.setAccessibilityLabel("Никнеймы по одному в строке")
        nicknameScroll.borderType = .bezelBorder
        nicknameScroll.heightAnchor.constraint(equalToConstant: 62).isActive = true
        let choices = store.characters.map { character in
            let toggle = NSSwitch()
            toggle.state = original?.characterIDs.contains(character.id) == true ? .on : .off
            let label = SettingsDataTable.label(character.name)
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            toggle.setContentHuggingPriority(.required, for: .horizontal)
            toggle.setAccessibilityTitleUIElement(label)
            let row = NSStackView(views: [label, toggle])
            row.alignment = .centerY
            return (id: character.id, toggle: toggle, row: row)
        }
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 5
        if choices.isEmpty {
            column.addArrangedFullWidth(SettingsDataTable.label("В списке пока нет персонажей.", secondary: true))
        } else {
            for choice in choices { column.addArrangedFullWidth(choice.row) }
        }

        let list = NSScrollView()
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.borderType = .bezelBorder
        let document = CharacterChoicesDocument()
        list.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        column.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(column)
        let inset: CGFloat = 8
        let height = min(155, column.fittingSize.height + 2 * inset + 2)
        NSLayoutConstraint.activate([
            list.heightAnchor.constraint(equalToConstant: height),
            document.widthAnchor.constraint(equalTo: list.contentView.widthAnchor),
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: inset),
            column.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -inset),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: inset),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -inset)
        ])
        alert.accessoryView = SettingsText.alertForm(width: 390, rows: [
            SettingsText.rowTitle("Никнеймы по одному в строке"), nicknameScroll,
            SettingsText.rowTitle("Персонажи"), list
        ])
        edit(alert, on: window, focus: nicknames) {
            try self.store.saveGroup(id: original?.id,
                                     nicknames: nicknames.string.components(separatedBy: .newlines),
                                     characterIDs: choices.compactMap { $0.toggle.state == .on ? $0.id : nil })
        }
    }

    private func edit(_ alert: NSAlert, on window: NSWindow, focus: NSView, save: @escaping () throws -> Void) {
        alert.addButton(withTitle: "Сохранить")
        alert.addButton(withTitle: "Отмена")
        alert.window.initialFirstResponder = focus
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            do { try save(); self?.showError(nil) }
            catch { self?.showError(error) }
        }
    }

    @objc private func confirmDelete(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue, let id = UUID(uuidString: key) else { return }
        switch page {
        case .characters:
            guard let character = store.characters.first(where: { $0.id == id }) else { return }
            confirm("Удалить «\(character.name)»?",
                    detail: "Персонаж будет удалён из списка и из всех групп P2C.", button: "Удалить") {
                try self.store.deleteCharacter(id)
            }
        case .associations:
            guard let group = store.groups.first(where: { $0.id == id }) else { return }
            confirm("Удалить группу P2C?",
                    detail: "Будут удалены связи группы «\(group.title)».", button: "Удалить") {
                try self.store.deleteGroup(id)
            }
        }
    }

    @objc private func confirmClear() {
        switch page {
        case .characters:
            confirm("Очистить список персонажей?",
                    detail: "Весь список, включая скрытые поиском строки, будет удалён. В группах P2C сохранятся никнеймы.",
                    button: "Очистить") { try self.store.clearCharacters() }
        case .associations:
            confirm("Очистить список ассоциаций?",
                    detail: "Будут удалены все группы P2C, включая скрытые поиском строки.",
                    button: "Очистить") { try self.store.clearGroups() }
        }
    }

    private func confirm(_ title: String, detail: String, button: String, action: @escaping () throws -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertSecondButtonReturn else { return }
            do { try action(); self?.showError(nil) }
            catch { self?.showError(error) }
        }
    }
}

private final class CharacterChoicesDocument: NSView {
    override var isFlipped: Bool { true }
}
