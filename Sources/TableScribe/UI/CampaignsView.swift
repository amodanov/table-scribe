import AppKit

final class CampaignsView: NSView, NSSearchFieldDelegate {
    private lazy var search = SettingsDataTable.searchField("Поиск по названию", delegate: self)
    private lazy var add = SettingsText.secondaryButton("Добавить компанию…", target: self, action: #selector(addCampaign))
    private lazy var clear = SettingsText.destructiveButton("Очистить список компаний", target: self, action: #selector(clearCampaigns))
    private lazy var grid = SettingsDataTable("Компании", columns: [
        .init(id: "name", title: "Название", width: 200),
        .init(id: "actions", title: "Действия", width: 92, fixed: true)
    ], height: 300, actions: [clear], empty: "Список компаний пуст")
    private var observer: NSObjectProtocol?

    override init(frame: NSRect = .zero) {
        super.init(frame: frame)
        let content = SettingsDataTable.section(search, grid: grid, actions: [add])
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        observer = NotificationCenter.default.addObserver(forName: CampaignCatalog.didChange, object: nil, queue: .main) {
            [weak self] _ in self?.reload()
        }
        reload()
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func controlTextDidChange(_ obj: Notification) { reload() }

    private func reload() {
        let catalog = CampaignCatalog.load()
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let rows = catalog.campaigns.filter { SettingsDataTable.matches(query, in: $0.name) }
        grid.showRows(rows.map { campaign in
            let edit = SettingsDataTable.iconButton("pencil", "Редактировать «\(campaign.name)»",
                                                    target: self, action: #selector(editCampaign(_:)))
            let delete = SettingsDataTable.iconButton("trash", "Удалить «\(campaign.name)»",
                                                      target: self, action: #selector(deleteCampaign(_:)))
            edit.identifier = NSUserInterfaceItemIdentifier(campaign.id.uuidString)
            delete.identifier = edit.identifier
            let actions = NSStackView(views: [edit, delete])
            actions.spacing = 4
            return [
                SettingsDataTable.padded(SettingsDataTable.label(campaign.name)),
                SettingsDataTable.padded(actions, layout: .trailing)
            ]
        })
        let empty = catalog.loadFailed ? "Не удалось открыть список компаний."
            : catalog.campaigns.isEmpty ? "Список компаний пуст" : "Совпадений не найдено"
        grid.showCount(catalog.campaigns.count, visible: rows.count, empty: empty)
        add.isEnabled = !catalog.loadFailed
        clear.isEnabled = !catalog.loadFailed && !catalog.campaigns.isEmpty
    }

    private func campaign(for button: NSButton) -> Campaign? {
        guard let key = button.identifier?.rawValue, let id = UUID(uuidString: key) else { return nil }
        return CampaignCatalog.load().campaigns.first { $0.id == id }
    }

    @objc private func addCampaign() { showEditor(nil, returningTo: add) }

    @objc private func editCampaign(_ sender: NSButton) {
        if let campaign = campaign(for: sender) { showEditor(campaign, returningTo: search) }
    }

    private func showEditor(_ campaign: Campaign?, returningTo focus: NSView) {
        guard let window else { return }
        let editor = CampaignEditor(campaign: campaign)
        editor.present(on: window) { [weak self, weak focus] in
            self?.window?.makeFirstResponder(focus)
        }
    }

    @objc private func deleteCampaign(_ sender: NSButton) {
        guard let campaign = campaign(for: sender) else { return }
        confirm("Удалить компанию?", detail: "«\(campaign.name)» исчезнет из списка «Компания».", button: "Удалить") {
            $0.remove(campaign.id)
        }
    }

    @objc private func clearCampaigns() {
        let count = CampaignCatalog.load().campaigns.count
        guard count > 0 else { return }
        confirm("Очистить список компаний?",
                detail: "Из списка будут удалены все компании, включая скрытые поиском.",
                button: "Очистить") { $0.clear() }
    }

    private func confirm(_ title: String, detail: String, button: String, mutate: @escaping (inout CampaignCatalog) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Отмена")
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertSecondButtonReturn else { return }
            var catalog = CampaignCatalog.load()
            mutate(&catalog)
            do { try catalog.save() }
            catch {
                let errorAlert = NSAlert(error: error)
                errorAlert.beginSheetModal(for: window)
            }
            window.makeFirstResponder(self.search)
        }
    }
}

private final class CampaignEditor: NSObject {
    private let campaign: Campaign?
    private let name = NSTextField(string: "")
    private let errorLabel = SettingsText.footnote("", width: 430)
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 490, height: 156),
                                styleMask: [.titled], backing: .buffered, defer: false)

    init(campaign: Campaign?) {
        self.campaign = campaign
        super.init()
        panel.title = campaign == nil ? "Добавить компанию" : "Редактировать компанию"
        panel.isReleasedWhenClosed = false
        name.stringValue = campaign?.name ?? ""
        name.placeholderString = "Например, Проклятие Страда"
        name.setAccessibilityLabel("Название компании")
        errorLabel.textColor = .systemRed
        errorLabel.maximumNumberOfLines = 2
        let cancel = NSButton(title: "Отмена", target: self, action: #selector(cancelEditor))
        cancel.keyEquivalent = "\u{1b}"
        let save = NSButton(title: campaign == nil ? "Добавить" : "Сохранить", target: self, action: #selector(saveEditor))
        save.keyEquivalent = "\r"
        let buttons = NSStackView(views: [cancel, save])
        buttons.spacing = 8

        let form = NSStackView()
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 7
        form.addArrangedFullWidth(SettingsText.rowTitle("Название компании"))
        form.addArrangedFullWidth(name)
        form.addArrangedFullWidth(errorLabel)
        let buttonRow = NSStackView(views: [NSView(), buttons])
        buttonRow.distribution = .fill
        form.addArrangedFullWidth(buttonRow)
        guard let content = panel.contentView else { return }
        form.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(form)
        NSLayoutConstraint.activate([
            form.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            form.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            form.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            form.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -16)
        ])
        name.nextKeyView = cancel
        cancel.nextKeyView = save
        save.nextKeyView = name
        panel.initialFirstResponder = name
    }

    func present(on window: NSWindow, completed: @escaping () -> Void) {
        window.beginSheet(panel) { [self] _ in
            panel.orderOut(nil)
            completed()
        }
    }

    @objc private func cancelEditor() { panel.sheetParent?.endSheet(panel, returnCode: .cancel) }

    @objc private func saveEditor() {
        guard panel.makeFirstResponder(nil) else { return }
        var catalog = CampaignCatalog.load()
        do {
            try catalog.update(id: campaign?.id, name: name.stringValue)
            try catalog.save()
            panel.sheetParent?.endSheet(panel, returnCode: .OK)
        } catch {
            errorLabel.stringValue = error.localizedDescription
            panel.makeFirstResponder(name)
        }
    }
}
