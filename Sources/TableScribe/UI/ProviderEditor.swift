import AppKit

/// Модальная форма добавления/редактирования AI-провайдера.
final class ProviderEditorWindow: NSWindowController, NSWindowDelegate {
    var onSave: ((AIProvider, String) -> Void)?
    var onCancel: (() -> Void)?
    var onChatGPTAccountChanged: ((String) -> Void)?

    private let provider: AIProvider
    private let existingNames: Set<String>

    private var nameField: NSTextField!
    private var kindControl: NSSegmentedControl!
    private var providerField: NSTextField!
    private var modelField: NSTextField!
    private var baseURLField: NSTextField!
    private var apiKeyField: NSSecureTextField!
    private var providerGroup: NSStackView!
    private var manualModelGroup: NSStackView!
    private var accountGroup: NSStackView!
    private var accountPopup: NSPopUpButton!
    private var connectButton: NSButton!
    private var connectRow: NSStackView!
    private var disconnectButton: NSButton!
    private var catalogGroup: NSStackView!
    private var catalogPopup: NSPopUpButton!
    private var loadModelsButton: NSButton!
    private var accounts: [ChatGPTProvider.Account] = []
    private var catalog: [ProviderModel] = []
    private var authTask: Task<Void, Never>?
    private var catalogTask: Task<Void, Never>?
    private var chatGPTModel = ""
    private var chatGPTAccountID = ""
    private var chatGPTCatalogAccount = ""
    private var baseURLGroup: NSStackView!
    private var apiKeyGroup: NSStackView!
    private var hint: NSTextField!
    private var testButton: NSButton!
    private var testLabel: NSTextField!
    private var isClosing = false

    init(provider: AIProvider, apiKey: String, existingNames: Set<String>) {
        self.provider = provider
        self.existingNames = existingNames
        if provider.kind == .chatgpt {
            chatGPTAccountID = provider.providerID
            chatGPTModel = provider.model
        }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 540),
                              styleMask: [.titled, .closable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = provider.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Новый провайдер"
            : "Редактировать провайдера"
        window.center()
        super.init(window: window)
        window.delegate = self
        build(apiKey: apiKey)
    }

    override init(window: NSWindow?) {
        fatalError("init(window:) is not supported")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func build(apiKey: String) {
        guard let content = window?.contentView else { return }

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        let title = NSTextField(labelWithString: "Профиль AI-провайдера")
        title.font = .boldSystemFont(ofSize: 14)
        let subtitle = NSTextField(wrappingLabelWithString: "Название профиля отображается при выборе провайдера.")
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor

        nameField = NSTextField()
        nameField.placeholderString = "Например, DeepSeek Flash"
        nameField.stringValue = provider.name

        let nameGroup = fieldGroup("Название", field: nameField)

        let kindLabel = label("Тип")
        kindControl = NSSegmentedControl(labels: ["OpenCode", "ChatGPT", "OpenAI API", "Anthropic API"],
                                         trackingMode: .selectOne,
                                         target: self,
                                         action: #selector(kindChanged))
        kindControl.segmentStyle = .rounded
        switch provider.kind {
        case .opencode: kindControl.selectedSegment = 0
        case .chatgpt: kindControl.selectedSegment = 1
        case .openai: kindControl.selectedSegment = 2
        case .anthropic: kindControl.selectedSegment = 3
        }
        let kindRow = NSStackView(views: [kindLabel, kindControl])
        kindRow.orientation = .horizontal
        kindRow.alignment = .centerY
        kindRow.spacing = 12

        providerField = NSTextField()
        providerField.placeholderString = "deepseek"
        providerField.stringValue = provider.kind == .opencode ? provider.providerID : ""
        providerGroup = fieldGroup("Провайдер OpenCode", field: providerField)

        modelField = NSTextField()
        modelField.placeholderString = "deepseek-flash"
        modelField.stringValue = provider.kind == .chatgpt ? "" : provider.model
        manualModelGroup = fieldGroup("Модель", field: modelField)

        accountPopup = NSPopUpButton()
        accountPopup.target = self
        accountPopup.action = #selector(accountChanged)
        connectButton = NSButton(title: "Continue with ChatGPT", target: self, action: #selector(connectChatGPT))
        disconnectButton = NSButton(title: "Выйти", target: self, action: #selector(disconnectChatGPT))
        let accountRow = NSStackView(views: [accountPopup, disconnectButton])
        accountRow.spacing = 8
        accountPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        accountGroup = fieldGroup("Аккаунт ChatGPT", field: accountRow)
        catalogPopup = NSPopUpButton()
        catalogPopup.target = self
        catalogPopup.action = #selector(modelChanged)
        catalogPopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        loadModelsButton = NSButton(title: "Загрузить модели", target: self, action: #selector(loadModels))
        let catalogRow = NSStackView(views: [catalogPopup, loadModelsButton])
        catalogRow.spacing = 8
        catalogGroup = fieldGroup("Доступные модели", field: catalogRow)

        baseURLField = NSTextField()
        baseURLField.placeholderString = "https://api.example.com/v1"
        baseURLField.stringValue = provider.baseURL
        baseURLGroup = fieldGroup("Базовый URL", field: baseURLField)

        apiKeyField = NSSecureTextField()
        apiKeyField.placeholderString = "если нужен"
        apiKeyField.stringValue = apiKey
        apiKeyGroup = fieldGroup("API-ключ", field: apiKeyField)

        hint = NSTextField(wrappingLabelWithString: "")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        testButton = NSButton(title: "Проверить подключение", target: self, action: #selector(testProvider))
        testButton.bezelStyle = .rounded
        testLabel = NSTextField(wrappingLabelWithString: "")
        testLabel.font = .systemFont(ofSize: 11)
        testLabel.textColor = .secondaryLabelColor
        testLabel.maximumNumberOfLines = 3
        let testRow = NSStackView(views: [testButton, testLabel])
        testRow.orientation = .horizontal
        testRow.alignment = .centerY
        testRow.spacing = 10

        let cancel = NSButton(title: "Отмена", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        cancel.bezelStyle = .rounded
        let save = NSButton(title: "Сохранить", target: self, action: #selector(save))
        save.keyEquivalent = "\r"
        save.bezelStyle = .rounded
        let footer = NSStackView(views: [cancel, save])
        footer.orientation = .horizontal
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(footer)

        connectRow = NSStackView(views: [connectButton, NSView()])
        let rows: [NSView] = [title, subtitle, nameGroup, kindRow, accountGroup, connectRow,
                              providerGroup, manualModelGroup, catalogGroup, baseURLGroup, apiKeyGroup,
                              hint, testRow]
        for row in rows {
            stack.addArrangedSubview(row)
            row.translatesAutoresizingMaskIntoConstraints = false
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),

            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: footer.topAnchor, constant: -12),
        ])

        kindChanged()
    }

    private func label(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = .secondaryLabelColor
        return field
    }

    private func fieldGroup(_ title: String, field: NSView) -> NSStackView {
        let stack = NSStackView(views: [label(title), field])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        field.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private var selectedKind: AIProviderKind {
        switch kindControl.selectedSegment {
        case 1: return .chatgpt
        case 2: return .openai
        case 3: return .anthropic
        default: return .opencode
        }
    }

    @objc private func kindChanged() {
        catalogTask?.cancel()
        catalogTask = nil
        catalog = []
        chatGPTCatalogAccount = ""
        let kind = selectedKind
        accountGroup.isHidden = kind != .chatgpt
        connectRow.isHidden = kind != .chatgpt
        catalogGroup.isHidden = kind.usesAPIKey
        providerGroup.isHidden = kind != .opencode
        manualModelGroup.isHidden = kind == .chatgpt
        baseURLGroup.isHidden = !kind.usesAPIKey
        apiKeyGroup.isHidden = !kind.usesAPIKey

        switch kind {
        case .anthropic:
            baseURLField.placeholderString = "https://api.anthropic.com"
            hint.stringValue = "Запросы к Anthropic Messages API. Ключ хранится в Keychain."
        case .openai:
            baseURLField.placeholderString = "https://api.openai.com/v1"
            hint.stringValue = "Запросы к OpenAI-совместимому Chat Completions API. Ключ хранится в Keychain."
        case .opencode:
            hint.stringValue = "Используется OpenCode 2 с провайдерами, подключёнными в OpenCode."
        case .chatgpt:
            hint.stringValue = "Используется подписка ChatGPT. Доступ и лимиты можно менять в настройках ChatGPT."
            refreshAccounts()
        }
        updateCatalog()
        setStatus("")
    }

    private func refreshAccounts() {
        Task { @MainActor [weak self] in
            let accounts = await ChatGPTProvider.shared.accounts()
            guard let self, !self.isClosing, self.selectedKind == .chatgpt else { return }
            self.applyAccounts(accounts)
            self.loadChatGPTCatalogIfNeeded()
        }
    }

    private var selectedAccount: ChatGPTProvider.Account? {
        accounts.first { $0.id == chatGPTAccountID }
    }

    private func applyAccounts(_ accounts: [ChatGPTProvider.Account]) {
        self.accounts = accounts
        accountPopup.removeAllItems()
        accountPopup.addItem(withTitle: "Добавить аккаунт")
        for account in accounts {
            accountPopup.addItem(withTitle: account.connected ? account.label : account.label + " (выход выполнен)")
            accountPopup.lastItem?.representedObject = account.id
        }
        let index = accountPopup.itemArray.firstIndex { ($0.representedObject as? String) == chatGPTAccountID }
        accountPopup.selectItem(at: index ?? 0)
        disconnectButton.isEnabled = authTask == nil && selectedAccount?.connected == true
        connectButton.isEnabled = authTask == nil
        accountPopup.isEnabled = authTask == nil
    }

    @objc private func accountChanged() {
        let id = accountPopup.selectedItem?.representedObject as? String ?? ""
        if id != chatGPTAccountID {
            chatGPTAccountID = id
            chatGPTModel = ""
        }
        applyAccounts(accounts)
        updateCatalog()
        loadChatGPTCatalogIfNeeded()
    }

    @objc private func connectChatGPT() {
        let previous = selectedAccount
        setStatus("Продолжите вход в браузере.")
        authTask = Task { @MainActor [weak self] in
            let result: Result<ChatGPTProvider.Account, Error>
            do {
                result = .success(try await ChatGPTProvider.shared.signIn(accountID: previous?.id) {
                    NSWorkspace.shared.open($0)
                })
            } catch { result = .failure(error) }
            let accounts = await ChatGPTProvider.shared.accounts()
            guard let self, !self.isClosing else { return }
            self.authTask = nil
            guard self.selectedKind == .chatgpt else { return }
            switch result {
            case .success(let account):
                self.onChatGPTAccountChanged?(account.id)
                if self.chatGPTAccountID != account.id {
                    self.chatGPTModel = ""
                }
                self.chatGPTAccountID = account.id
                self.chatGPTCatalogAccount = ""
                if account.hasPlan {
                    self.confirmPlanUsage()
                } else {
                    self.setStatus(ChatGPTError.plan.localizedDescription, error: true)
                }
            case .failure(let error):
                self.setStatus(error.localizedDescription, error: true)
            }
            self.applyAccounts(accounts)
            self.updateCatalog()
            self.loadChatGPTCatalogIfNeeded()
        }
        applyAccounts(accounts)
    }

    private func confirmPlanUsage() {
        let key = "chatgpt-subscription-welcome-shown"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let alert = NSAlert()
        alert.messageText = "TableScribe использует вашу подписку ChatGPT"
        alert.informativeText = "Запросы расходуют лимит вашего плана. Управлять использованием можно в настройках ChatGPT."
        alert.addButton(withTitle: "Понятно")
        alert.runModal()
        UserDefaults.standard.set(true, forKey: key)
    }

    @objc private func disconnectChatGPT() {
        let id = chatGPTAccountID
        authTask = Task { @MainActor [weak self] in
            var failure: Error?
            do { try await ChatGPTProvider.shared.signOut(id) }
            catch { failure = error }
            self?.onChatGPTAccountChanged?(id)
            let accounts = await ChatGPTProvider.shared.accounts()
            guard let self, !self.isClosing else { return }
            self.authTask = nil
            guard self.selectedKind == .chatgpt else { return }
            self.chatGPTCatalogAccount = ""
            self.applyAccounts(accounts)
            self.updateCatalog()
            self.setStatus(failure?.localizedDescription ?? "Выход выполнен.", error: failure != nil)
        }
        applyAccounts(accounts)
    }

    private func loadChatGPTCatalogIfNeeded() {
        guard selectedAccount?.hasPlan == true, chatGPTCatalogAccount != chatGPTAccountID else {
            updateCatalog()
            return
        }
        loadModels()
    }

    @objc private func loadModels() {
        let kind = selectedKind
        let accountID = chatGPTAccountID
        if kind == .chatgpt, selectedAccount?.hasPlan != true { return }
        catalogTask?.cancel()
        catalog = []
        updateCatalog()
        loadModelsButton.isEnabled = false
        setStatus("Загружаю модели…")
        catalogTask = Task { @MainActor [weak self] in
            do {
                let models = try await (kind == .chatgpt
                    ? ChatGPTProvider.shared.models(accountID: accountID)
                    : OpenCodeProvider.models())
                guard let self, !self.isClosing, !Task.isCancelled, self.selectedKind == kind,
                      kind != .chatgpt || self.chatGPTAccountID == accountID else { return }
                self.catalog = models
                self.chatGPTCatalogAccount = kind == .chatgpt ? accountID : ""
                if kind == .chatgpt && self.chatGPTModel.isEmpty, let first = models.first {
                    self.chatGPTModel = first.id
                }
                self.catalogTask = nil
                self.updateCatalog()
                self.setStatus(models.isEmpty ? "Доступные модели не найдены." : "")
            } catch {
                guard let self, !self.isClosing, !Task.isCancelled else { return }
                self.catalogTask = nil
                self.updateCatalog()
                self.setStatus(error.localizedDescription, error: true)
            }
        }
    }

    private func updateCatalog() {
        let chatGPT = selectedKind == .chatgpt
        let enabled = !chatGPT || selectedAccount?.hasPlan == true
        catalogPopup.removeAllItems()
        catalogPopup.addItem(withTitle: chatGPT && !chatGPTModel.isEmpty ? chatGPTModel : "Выбрать модель")
        for (index, model) in catalog.enumerated() {
            catalogPopup.addItem(withTitle: model.title)
            catalogPopup.lastItem?.tag = index + 1
        }
        if chatGPT, let index = catalog.firstIndex(where: { $0.id == chatGPTModel }) {
            catalogPopup.selectItem(at: index + 1)
        }
        catalogPopup.isEnabled = enabled && !catalog.isEmpty
        loadModelsButton.isEnabled = enabled && catalogTask == nil
    }

    @objc private func modelChanged() {
        let index = (catalogPopup.selectedItem?.tag ?? 0) - 1
        guard catalog.indices.contains(index) else { return }
        let model = catalog[index]
        if selectedKind == .chatgpt {
            chatGPTModel = model.id
        } else {
            providerField.stringValue = model.providerID
            modelField.stringValue = model.id
        }
    }

    private func currentProvider() -> AIProvider {
        var result = provider
        result.name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        result.kind = selectedKind
        result.providerID = selectedKind == .chatgpt ? chatGPTAccountID
            : providerField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        result.model = selectedKind == .chatgpt ? chatGPTModel
            : modelField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        result.baseURL = selectedKind.usesAPIKey ? baseURLField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return result
    }

    @objc private func testProvider() {
        let candidate = currentProvider()
        guard !candidate.model.isEmpty else { setStatus("Выберите модель.", error: true); return }
        testButton.isEnabled = false
        setStatus("Проверяю саммари и разметку…")
        let key = apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        MarkdownArchiveAnalysis.testProvider(candidate, apiKey: key) { [weak self] result in
            guard let self, !self.isClosing else { return }
            self.testButton.isEnabled = true
            guard self.currentProvider().kind == candidate.kind,
                  self.currentProvider().providerID == candidate.providerID,
                  self.currentProvider().model == candidate.model else { return }
            switch result {
            case .success:
                self.setStatus("Саммари получено, три типа реплик распознаны.")
                self.testLabel.textColor = .systemGreen
            case .failure(let error):
                self.setStatus(error.localizedDescription, error: true)
            }
        }
    }

    private func setStatus(_ text: String, error: Bool = false) {
        testLabel.stringValue = text
        testLabel.textColor = error ? .systemOrange : .secondaryLabelColor
    }

    @objc private func save() {
        var candidate = currentProvider()
        guard !candidate.name.isEmpty else {
            alert("Укажите название провайдера.")
            return
        }
        guard !candidate.model.isEmpty else {
            alert("Укажите модель.")
            return
        }
        if candidate.kind == .chatgpt {
            guard !candidate.providerID.isEmpty else {
                alert("Подключите аккаунт ChatGPT.")
                return
            }
        } else if candidate.kind == .opencode {
            guard !candidate.providerID.isEmpty else {
                alert("Укажите provider ID OpenCode.")
                return
            }
        } else {
            guard !candidate.baseURL.isEmpty else {
                alert("Укажите базовый URL для своего API.")
                return
            }
            do {
                candidate.baseURL = try AIProviderURL.validateBase(candidate.baseURL)
            } catch {
                alert(error.localizedDescription)
                return
            }
        }
        let duplicate = existingNames.contains {
            $0.lowercased() == candidate.name.lowercased()
        }
        guard !duplicate else {
            alert("Провайдер с таким названием уже существует.")
            return
        }

        let key = candidate.kind.usesAPIKey
            ? apiKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        onSave?(candidate, key)
        closeSheet()
    }

    @objc private func cancel() {
        onCancel?()
        closeSheet()
    }

    func windowWillClose(_ notification: Notification) {
        guard !isClosing else { return }
        isClosing = true
        authTask?.cancel()
        catalogTask?.cancel()
        NSApp.stopModal(withCode: .cancel)
        onCancel?()
    }

    private func closeSheet() {
        guard !isClosing else { return }
        isClosing = true
        authTask?.cancel()
        catalogTask?.cancel()
        NSApp.stopModal(withCode: .OK)
        window?.close()
    }

    private func alert(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Проверьте профиль"
        alert.informativeText = message
        alert.runModal()
    }
}
