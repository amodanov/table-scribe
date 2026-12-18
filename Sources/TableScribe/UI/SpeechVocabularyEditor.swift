import AppKit

/// Changes stay in the settings draft until the user saves.
final class SpeechVocabularyEditor: NSView, NSSearchFieldDelegate {
    private lazy var search = SettingsDataTable.searchField("Поиск по терминам", delegate: self)
    private lazy var addButton = SettingsText.secondaryButton(
        "Добавить термин", target: self, action: #selector(addTerm))
    private lazy var clearButton = SettingsText.destructiveButton(
        "Очистить словарь", target: self, action: #selector(clearTerms))
    private lazy var grid = SettingsDataTable("Словарь технических терминов", columns: [
        .init(id: "term", title: "Термин", width: 480),
        .init(id: "actions", title: "Действия", width: 98, fixed: true)
    ], height: SettingsStyle.tablePanelHeight + 28 * 10.5, actions: [clearButton])
    private let usageStatus = SettingsText.footnote("")
    private var rows: [String] = []
    private var baseline: [String] = []
    private var editing: (field: NSTextField, save: NSButton, hint: NSTextField, original: String?)?

    var terms: [String] { SpeechVocabulary.normalize(rows) }
    var hasChanges: Bool { rows != baseline }

    override init(frame: NSRect) {
        super.init(frame: frame)
        let content = NSStackView()
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        content.addArrangedFullWidth(SettingsDataTable.toolbar(search, actions: [addButton]))
        content.addArrangedFullWidth(grid)
        let description = "Словарь подсказывает модели слова, в которых она чаще всего ошибается, например имена персонажей, названия мест и игровые термины."
        let details = NSStackView()
        details.orientation = .vertical
        details.alignment = .leading
        details.spacing = 4
        details.addArrangedFullWidth(SettingsText.footnote(description))
        details.addArrangedFullWidth(usageStatus)
        details.setCustomSpacing(8, after: usageStatus)
        details.addArrangedFullWidth(content)
        let section = SettingsSection(title: "Словарь", card: details)
        addSubview(section)
        section.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            section.leadingAnchor.constraint(equalTo: leadingAnchor),
            section.trailingAnchor.constraint(equalTo: trailingAnchor),
            section.topAnchor.constraint(equalTo: topAnchor),
            section.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func updateUsage(_ active: Bool) {
        usageStatus.stringValue = active ? "Словарь используется."
            : "Словарь не используется. Проверьте блок «Настройки распознавания»."
    }

    func load(_ terms: [String]) {
        rows = SpeechVocabulary.normalize(terms)
        baseline = rows
        reload()
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === search {
            reload()
        } else if let editing, notification.object as? NSTextField === editing.field {
            updateEditor()
        }
    }

    private func reload() {
        let visible = rows.filter { SettingsDataTable.matches(search.stringValue, in: $0) }
        grid.showRows(visible.map { term in
            let edit = SettingsDataTable.iconButton("pencil", "Редактировать «\(term)»",
                                                    target: self, action: #selector(editTerm(_:)))
            let delete = SettingsDataTable.iconButton("trash", "Удалить «\(term)»",
                                                      target: self, action: #selector(deleteTerm(_:)))
            for button in [edit, delete] { button.identifier = NSUserInterfaceItemIdentifier(term) }
            delete.contentTintColor = .systemRed
            let actions = NSStackView(views: [edit, delete])
            actions.spacing = 4
            return [SettingsDataTable.padded(SettingsDataTable.label(term)),
                    SettingsDataTable.padded(actions, layout: .trailing)]
        })
        grid.showCount(rows.count, visible: visible.count, empty: rows.isEmpty
                      ? "В словаре пока нет терминов." : "Совпадений не найдено.")
        clearButton.isEnabled = !rows.isEmpty
        addButton.isEnabled = rows.count < SpeechVocabulary.maximumTerms
    }

    @objc private func addTerm() { edit(original: nil) }

    @objc private func editTerm(_ sender: NSButton) {
        guard let term = sender.identifier?.rawValue, rows.contains(term) else { return }
        edit(original: term)
    }

    private func edit(original: String?) {
        guard let window, editing == nil else { return }
        let alert = NSAlert()
        alert.messageText = original == nil ? "Новый термин" : "Редактировать термин"
        let save = alert.addButton(withTitle: "Сохранить")
        alert.addButton(withTitle: "Отмена")
        let field = NSTextField(string: original ?? "")
        field.placeholderString = "Термин"
        field.setAccessibilityLabel("Термин")
        field.delegate = self
        let hint = SettingsText.footnote("", width: 330, warning: true)
        hint.maximumNumberOfLines = 1
        hint.heightAnchor.constraint(equalToConstant: 16).isActive = true
        alert.accessoryView = SettingsText.alertForm(width: 330, rows: [field, hint])
        alert.window.initialFirstResponder = field
        editing = (field, save, hint, original)
        updateEditor()
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            defer { editing = nil }
            guard response == .alertFirstButtonReturn, let updated = editedTerms() else { return }
            rows = updated
            reload()
        }
    }

    private func editedTerms() -> [String]? {
        guard let editing else { return nil }
        let term = editing.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, term.rangeOfCharacter(from: .newlines) == nil else { return nil }
        var updated = rows
        if let original = editing.original {
            guard let index = updated.firstIndex(of: original) else { return nil }
            updated[index] = term
        } else {
            updated.append(term)
        }
        guard case .success(let validated) = SpeechVocabulary.validate(updated),
              validated.count == updated.count else { return nil }
        return validated
    }

    private func updateEditor() {
        guard let editing else { return }
        editing.save.isEnabled = editedTerms() != nil
        let term = editing.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if term.count > SpeechVocabulary.maximumTermLength {
            editing.hint.stringValue = "До \(SpeechVocabulary.maximumTermLength) символов."
        } else if term.rangeOfCharacter(from: .newlines) != nil {
            editing.hint.stringValue = "Введите один термин или фразу."
        } else if !term.isEmpty && !editing.save.isEnabled {
            editing.hint.stringValue = "Этот термин уже есть в словаре."
        } else {
            editing.hint.stringValue = ""
        }
    }

    @objc private func deleteTerm(_ sender: NSButton) {
        guard let term = sender.identifier?.rawValue, rows.contains(term) else { return }
        confirm("Удалить «\(term)»?", detail: "Термин будет удалён из словаря после сохранения настроек.",
                button: "Удалить") { $0.removeAll { $0 == term } }
    }

    @objc private func clearTerms() {
        guard !rows.isEmpty else { return }
        confirm("Очистить словарь?", detail: "После сохранения настроек будут удалены все термины, включая скрытые поиском.",
                button: "Очистить") { $0.removeAll() }
    }

    private func confirm(_ title: String, detail: String, button: String, change: @escaping (inout [String]) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Отмена")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            change(&rows)
            reload()
        }
    }
}
