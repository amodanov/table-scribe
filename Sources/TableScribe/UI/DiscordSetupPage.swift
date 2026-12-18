import AppKit
import Combine

final class DiscordSetupPage: NSStackView, NSTextFieldDelegate {
    private static let portal = URL(string: "https://discord.com/developers/applications")!
    private static let guide = URL(string: "https://docs.discord.com/developers/quick-start/getting-started")!
    private static let permissions = URL(string: "https://docs.discord.com/developers/topics/permissions")!
    private static let account = DiscordRecording.keychainAccount

    private let connection: DiscordBotConnection
    private var connectionUpdates: AnyCancellable?
    private var connectionStatus: DiscordBotConnection.Status = .idle
    private var isSavingToken = false
    private var task: Task<Void, Never>?
    private var editing = false
    private var error: String?
    private let tokenField = NSSecureTextField(string: "")
    private lazy var saveButton = button("Проверить и сохранить", #selector(saveToken))

    init(connection: DiscordBotConnection) {
        self.connection = connection
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = SettingsStyle.sectionSpacing
        tokenField.placeholderString = "Токен бота"
        tokenField.setAccessibilityLabel("Токен бота")
        tokenField.identifier = NSUserInterfaceItemIdentifier("discord-token")
        tokenField.delegate = self
        tokenField.target = self
        tokenField.action = #selector(saveToken)
        tokenField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        tokenField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        connectionUpdates = connection.$status.sink { [weak self] in self?.updateConnection($0) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func updateConnection(_ status: DiscordBotConnection.Status) {
        connectionStatus = status
        if !isSavingToken && !editing { render() }
    }

    func close() {
        task?.cancel()
        task = nil
        isSavingToken = false
        editing = false
        tokenField.stringValue = ""
        error = nil
        render()
    }

    private func render() {
        tokenField.removeFromSuperview()
        saveButton.removeFromSuperview()
        for view in arrangedSubviews {
            removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        if editing {
            showSetup()
        } else {
            switch connectionStatus {
            case .idle, .missingToken:
                showSetup()
            case .checking:
                showBot()
                showServerAccessStatus(title: "Проверяем доступ к серверам",
                    subtitle: "TableScribe ищет доступные голосовые каналы.")
            case .failed:
                showBot()
                showServerAccessStatus(title: "Список серверов недоступен",
                    subtitle: "Список серверов доступен после подключения бота к Discord.")
            case .connected(let bot, let access):
                showBot(bot)
                switch access {
                case .available(let servers) where servers.isEmpty:
                    showInvitation()
                case .available(let servers):
                    showServers(servers)
                case .failed(let reason):
                    showServerAccessStatus(title: "Не удалось проверить доступ к серверам",
                        subtitle: reason, canRetry: true)
                }
            }
        }
        showHelp()
    }

    private func showSetup() {
        let body = SettingsCard(separatorHeight: 1)
        if editing {
            body.addRow(step("1", title: "Вставьте новый токен", views: [
                description("Скопируйте токен из раздела **Bot** в Discord Developer Portal. Прежний токен в Связке ключей заменится только после успешной проверки."),
                line([externalButton("Discord Developer Portal", #selector(openPortal), link: true), NSView()]),
                tokenControls(),
            ]))
            body.addRow(SettingsContentRow(line([button("Отменить замену", #selector(cancelEdit)), NSView()])))
            addArrangedFullWidth(SettingsSection(title: "Замена токена", card: body))
            return
        }

        let portal = externalButton("Открыть Discord Developer Portal", #selector(openPortal))
        if tokenField.stringValue.isEmpty { emphasize(portal) }
        let existing = SettingsText.linkButton("У меня уже есть токен", target: self, action: #selector(focusToken))
        body.addRow(step("1", title: "Создайте бота в Discord", views: [
            description("Нажмите **New Application**, укажите имя бота и нажмите **Create**.\nDiscord создаст бота вместе с приложением."),
            line([portal, existing, NSView()]),
        ]))
        body.addRow(step("2", title: "Вставьте токен в TableScribe", views: [
            description("На портале откройте **Bot** → **Reset Token**. Подтвердите сброс и нажмите **Copy**."),
            SettingsText.footnote("Если токен уже есть, вставьте его без сброса. При сбросе старый токен перестанет работать."),
            tokenControls(),
        ]))
        body.addRow(step("3", title: "Добавьте бота на сервер", pending: true, views: [
            description("После проверки токена нажмите «Добавить на сервер» и выберите сервер в Discord.\nДля установки понадобится право «Управлять сервером»."),
        ]))
        addArrangedFullWidth(section("Подключение бота", body, trailing: externalButton("Инструкция Discord", #selector(openGuide), link: true)))
    }

    private func tokenControls() -> NSView {
        let controls = column(spacing: 8)
        let lock = symbol("lock", size: 15)
        let paste = SettingsText.linkButton("Вставить", target: self, action: #selector(pasteToken))
        tokenField.isEnabled = !isSavingToken
        paste.isEnabled = !isSavingToken
        saveButton.title = isSavingToken ? "Проверяем…" : "Проверить и сохранить"
        updateSaveButton()
        controls.addArrangedFullWidth(line([lock, tokenField, paste, saveButton]))
        if let error { controls.addArrangedFullWidth(errorLabel(error)) }
        controls.addArrangedFullWidth(SettingsText.footnote("TableScribe сохранит токен в Связке ключей macOS. Никому его не отправляйте."))
        return controls
    }

    private func showBot(_ bot: DiscordSetup.Bot? = nil) {
        let body = SettingsCard(separatorHeight: 1)
        let edit = button("Изменить токен…", #selector(editToken))
        edit.isEnabled = !isSavingToken && !connectionStatus.isChecking
        let avatar = NSImageView(image: Self.mark(size: 40))
        avatar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([avatar.widthAnchor.constraint(equalToConstant: 40),
                                     avatar.heightAnchor.constraint(equalToConstant: 40)])
        body.addRow(summary(leading: avatar, title: bot?.displayName ?? "Бот Discord",
            subtitle: connectionStatus.isConnected ? "Токен проверен и сохранён в Связке ключей macOS."
                : "Токен сохранён в Связке ключей macOS.", actions: [edit]))
        switch connectionStatus {
        case .checking:
            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)
            body.addRow(SettingsContentRow(line([
                spinner, SettingsText.rowTitle("Проверяем связь с ботом Discord…"), NSView(),
            ], spacing: 12), verticalInset: 12))
        case .failed(let reason):
            body.addRow(summary(leading: symbol("exclamationmark.triangle", size: 18, color: .systemRed),
                title: "Нет связи с ботом Discord", subtitle: reason, actions: [retryButton(primary: true)]))
        default: break
        }
        addArrangedFullWidth(SettingsSection(title: "Бот", card: body))
    }

    private func showServerAccessStatus(title: String, subtitle: String, canRetry: Bool = false) {
        let body = SettingsCard()
        body.addRow(summary(leading: symbol("server.rack", size: 20),
            title: title, subtitle: subtitle, actions: canRetry ? [retryButton(primary: true)] : []))
        addArrangedFullWidth(SettingsSection(title: "Доступ к серверу", card: body))
    }

    private func showInvitation() {
        let body = SettingsCard(separatorHeight: 1)
        body.addRow(step("✓", title: "Бот создан", views: []))
        body.addRow(step("✓", title: "Токен проверен", views: []))
        let invite = externalButton("Добавить на сервер", #selector(inviteBot))
        emphasize(invite)
        let views: [NSView] = [
            description("Выберите **Добавить на сервер** в Discord, укажите сервер и нажмите **Авторизовать**. Затем вернитесь в TableScribe."),
            description("Бот запросит два права — просматривать каналы и подключаться к ним."),
            line([invite, retryButton(), NSView()]),
            errorLabel("Бота пока нет на сервере. Завершите авторизацию в Discord и повторите проверку."),
            SettingsText.footnote("Для установки нужно право «Управлять сервером»."),
        ]
        body.addRow(step("3", title: "Добавьте бота на сервер", views: views))
        addArrangedFullWidth(SettingsSection(title: "Подключение к серверу", card: body))
    }

    private func showServers(_ servers: [DiscordSetup.ServerAccess]) {
        let body = SettingsCard(separatorHeight: 1)
        for (index, server) in servers.enumerated() {
            let channels = server.channels ?? []
            let info = channels.map(\.name).joined(separator: " · ")
            var actions: [NSView] = []
            if !channels.isEmpty {
                let ok = SettingsText.rowTitle("✓ Доступ есть")
                ok.font = .systemFont(ofSize: 12, weight: .medium)
                ok.setContentCompressionResistancePriority(.required, for: .horizontal)
                ok.textColor = .systemGreen
                actions.append(ok)
            }
            if index == 0 { actions.append(retryButton()) }
            body.addRow(summary(leading: symbol("speaker.wave.2", size: 22), title: server.name,
                subtitle: server.channels == nil ? "Не удалось проверить сервер" : channels.isEmpty ? "Нет доступных голосовых каналов" : info,
                actions: actions, warning: channels.isEmpty))
        }
        if servers.contains(where: { $0.channels?.isEmpty == true }) {
            body.addRow(SettingsContentRow(description("В Discord откройте **Настроить канал → Права доступа**. Добавьте бота и разрешите ему **Просматривать канал** и **Подключаться**. Затем нажмите «Проверить снова».")))
        }
        addArrangedFullWidth(section("Доступ к серверу", body,
            trailing: externalButton("Добавить на другой сервер", #selector(inviteBot), link: true)))

        if servers.contains(where: { $0.channels?.isEmpty == false }) {
            let start = SettingsCard()
            let instructions = column(spacing: 3)
            instructions.addArrangedFullWidth(SettingsText.rowTitle("Откройте главное окно TableScribe"))
            instructions.addArrangedFullWidth(SettingsText.rowSubtitle("Выберите компанию и голосовой канал, затем нажмите «Начать сессию». Если доступен только один канал, он будет выбран автоматически."))
            start.addRow(SettingsContentRow(instructions, verticalInset: 12))
            let section = SettingsSection(title: "Как начать запись", card: start)
            section.setCustomSpacing(12, after: start)
            let notice = SettingsText.rowSubtitle("Перед записью получите согласие участников. Проверка доступа не запускает запись.", width: 660)
            notice.font = .systemFont(ofSize: 12)
            notice.textColor = SettingsStyle.helpDetail
            let icon = symbol("info.circle", size: 14, color: SettingsStyle.helpDetail)
            icon.widthAnchor.constraint(equalToConstant: 16).isActive = true
            let note = line([icon, notice], spacing: 7)
            section.addArrangedFullWidth(SettingsContentRow(note, verticalInset: 0, horizontalInset: 3))
            addArrangedFullWidth(section)
        }
    }

    private func showHelp() {
        let body = SettingsCard(separatorHeight: 1)
        func add(_ title: String, _ detail: String, link: String, action: Selector) {
            let disclosure = SettingsDisclosure(title: title, content: [
                description(detail), line([externalButton(link, action, link: true), NSView()]),
            ])
            body.addRow(disclosure)
        }
        add("Где найти токен существующего бота?",
            "Выберите приложение на портале и перейдите в **Bot**. Если токен уже сохранён, используйте его. Если потеряли, нажмите **Reset Token** и замените старый токен в приложениях, где он использовался.",
            link: "Discord Developer Portal", action: #selector(openPortal))
        add("Почему моего сервера нет в списке?",
            "Войдите под учётной записью с правом «Управлять сервером». В настройках приложения на портале откройте **Installation** и включите **Guild Install**.",
            link: "Инструкция Discord", action: #selector(openGuide))
        add("Какие права нужны боту?",
            "Для голосового канала нужны **View Channels** (просмотр каналов) и **Connect** (подключение). Если канал закрытый, добавьте бота в разрешения канала.",
            link: "Описание прав", action: #selector(openPermissions))
        addArrangedFullWidth(SettingsSection(title: "Помощь", card: body))
    }

    @objc private func openPortal() { NSWorkspace.shared.open(Self.portal) }
    @objc private func openGuide() { NSWorkspace.shared.open(Self.guide) }
    @objc private func openPermissions() { NSWorkspace.shared.open(Self.permissions) }
    @objc private func inviteBot() {
        guard case .connected(let bot, _) = connectionStatus else { return }
        NSWorkspace.shared.open(bot.invitation)
    }

    @objc private func focusToken() {
        tokenField.scrollToVisible(tokenField.bounds)
        window?.makeFirstResponder(tokenField)
    }

    @objc private func pasteToken() {
        guard !isSavingToken, let value = NSPasteboard.general.string(forType: .string) else { return }
        // Завершаем редактирование, чтобы field editor не вернул старое значение.
        window?.makeFirstResponder(nil)
        tokenField.stringValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        updateSaveButton()
        focusToken()
    }

    @objc private func editToken() {
        guard !isSavingToken && !connectionStatus.isChecking else { return }
        editing = true
        error = nil
        render()
        focusToken()
    }

    @objc private func cancelEdit() {
        task?.cancel()
        task = nil
        isSavingToken = false
        window?.makeFirstResponder(nil)
        tokenField.stringValue = ""
        editing = false
        error = nil
        render()
    }

    @objc private func saveToken() {
        guard !isSavingToken && !connectionStatus.isChecking else { return }
        let value = (tokenField.currentEditor()?.string ?? tokenField.stringValue)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        window?.makeFirstResponder(nil)
        let setup: DiscordSetup
        do {
            setup = try DiscordSetup(token: value)
        } catch {
            self.error = error.localizedDescription
            render()
            focusToken()
            return
        }

        isSavingToken = true
        error = nil
        render()
        task = Task { [weak self] in
            do {
                let identity = try await setup.verifyToken()
                try Task.checkCancellation()
                guard let self else { return }
                guard Keychain.set(value, for: Self.account) else { throw DiscordSetup.Failure.storage }
                self.editing = false
                self.tokenField.stringValue = ""
                self.finishRequest(focus: nil)
                await self.connection.check(verifiedBot: identity)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.error = error.localizedDescription
                self.finishRequest(focus: self.tokenField)
            }
        }
    }

    @objc private func recheckConnection() {
        guard !isSavingToken && !connectionStatus.isChecking else { return }
        error = nil
        Task { [connection] in await connection.check() }
    }

    private func finishRequest(focus: NSView?) {
        task = nil
        isSavingToken = false
        render()
        if let focus, focus.window?.isKeyWindow == true {
            window?.makeFirstResponder(focus)
        }
    }

    func controlTextDidChange(_ obj: Notification) { updateSaveButton() }

    private func updateSaveButton() {
        let value = tokenField.currentEditor()?.string ?? tokenField.stringValue
        saveButton.isEnabled = !isSavingToken && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        saveButton.bezelColor = saveButton.isEnabled ? .controlAccentColor : nil
    }

    private func retryButton(primary: Bool = false) -> NSButton {
        let control = button("Проверить снова", #selector(recheckConnection))
        if primary { emphasize(control) }
        return control
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        SettingsText.secondaryButton(title, target: self, action: action)
    }

    private func emphasize(_ control: NSButton) {
        control.bezelColor = .controlAccentColor
    }

    private func externalButton(_ title: String, _ action: Selector, link: Bool = false) -> NSButton {
        let control: NSButton
        if link {
            control = SettingsExternalLink(title: title, target: self, action: action)
            control.isBordered = false
            control.font = .systemFont(ofSize: 12)
            control.contentTintColor = SettingsStyle.helpLink
            control.alignment = .left
            control.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        } else {
            control = button(title, action)
            control.image = NSImage(systemSymbolName: "arrow.up.right.square", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
        }
        control.imagePosition = .imageTrailing
        control.imageHugsTitle = true
        return control
    }

    private func section(_ title: String, _ card: SettingsCard, trailing: NSButton) -> NSView {
        let stack = column(spacing: SettingsStyle.sectionTitleSpacing)
        stack.addArrangedFullWidth(line([SettingsText.sectionTitle(title), NSView(), trailing]))
        stack.addArrangedFullWidth(card)
        return stack
    }

    private func step(_ number: String, title: String, pending: Bool = false, views: [NSView]) -> NSView {
        let completed = number == "✓"
        let label = NSTextField(labelWithString: number)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.alignment = .center
        label.textColor = completed ? .white : pending ? .secondaryLabelColor : .systemIndigo
        let circle = NSBox()
        circle.boxType = .custom
        circle.cornerRadius = 12.5
        circle.borderWidth = 0
        circle.fillColor = completed ? .systemGreen : (pending ? NSColor.secondaryLabelColor : .systemIndigo).withAlphaComponent(0.13)
        circle.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        circle.addSubview(label)
        NSLayoutConstraint.activate([circle.widthAnchor.constraint(equalToConstant: 25),
                                     circle.heightAnchor.constraint(equalToConstant: 25),
                                     label.centerXAnchor.constraint(equalTo: circle.centerXAnchor),
                                     label.centerYAnchor.constraint(equalTo: circle.centerYAnchor)])
        let heading = SettingsText.sectionTitle(title)
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .top
        row.spacing = 12
        let text = column(spacing: 8)
        text.addArrangedFullWidth(SettingsContentRow(heading, verticalInset: 4, horizontalInset: 0))
        views.forEach { text.addArrangedFullWidth($0) }
        row.addArrangedSubview(circle)
        row.addArrangedSubview(text)
        text.translatesAutoresizingMaskIntoConstraints = false
        text.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -37).isActive = true
        return SettingsContentRow(row, verticalInset: completed ? 11 : 17)
    }

    private func summary(leading: NSView, title: String, subtitle: String, actions: [NSView],
                         warning: Bool = false) -> NSView {
        let details = column(spacing: 3)
        let heading = SettingsText.sectionTitle(title)
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        let caption = SettingsText.rowTitle(subtitle)
        caption.font = .systemFont(ofSize: 11.5)
        caption.textColor = warning ? .systemRed : .secondaryLabelColor
        for field in [heading, caption] {
            field.lineBreakMode = .byTruncatingTail
            field.toolTip = field.stringValue
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            details.addArrangedFullWidth(field)
        }
        for view in [leading] + actions {
            view.setContentHuggingPriority(.required, for: .horizontal)
            view.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        details.setContentHuggingPriority(.init(1), for: .horizontal)
        details.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        return SettingsContentRow(line([leading, details] + actions, spacing: 12), verticalInset: 12)
    }

    private func description(_ text: String) -> NSTextField {
        let label = SettingsText.rowSubtitle("")
        let result = NSMutableAttributedString(string: "")
        for (index, fragment) in text.components(separatedBy: "**").enumerated() {
            let bold = !index.isMultiple(of: 2)
            result.append(NSAttributedString(string: fragment, attributes: [
                .font: NSFont.systemFont(ofSize: 12.5, weight: bold ? .semibold : .regular),
                .foregroundColor: bold ? SettingsStyle.helpTitle : SettingsStyle.helpDetail,
            ]))
        }
        label.attributedStringValue = result
        // Ширина текста определяется страницей настроек, в том числе при прокрутке.
        label.preferredMaxLayoutWidth = 630
        return label
    }

    private func errorLabel(_ message: String) -> NSView {
        let text = SettingsText.rowSubtitle(message)
        text.textColor = .systemRed
        text.preferredMaxLayoutWidth = 590
        return line([symbol("exclamationmark.circle", size: 15, color: .systemRed), text, NSView()], spacing: 5)
    }

    private func column(spacing: CGFloat) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private func line(_ views: [NSView], spacing: CGFloat = SettingsStyle.controlSpacing) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.distribution = .fill
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    private func symbol(_ name: String, size: CGFloat, color: NSColor = .secondaryLabelColor) -> NSImageView {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: size, weight: .medium))
        let view = NSImageView()
        view.image = image
        view.contentTintColor = color
        view.setContentCompressionResistancePriority(.required, for: .horizontal)
        return view
    }

    static func mark(size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: true) { bounds in
            let indigo = NSColor(srgbRed: 88 / 255, green: 101 / 255, blue: 242 / 255, alpha: 1)
            indigo.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: size * 0.26, yRadius: size * 0.26).fill()
            let scale = size * 0.032
            func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                NSPoint(x: bounds.midX + x * scale, y: bounds.midY + y * scale)
            }
            let shape = NSBezierPath()
            shape.move(to: point(-7, -5))
            shape.curve(to: point(7, -5), controlPoint1: point(-3, -7), controlPoint2: point(3, -7))
            shape.curve(to: point(10, 4), controlPoint1: point(9, -2), controlPoint2: point(10, 0))
            shape.line(to: point(5, 6.6))
            shape.line(to: point(4, 5))
            shape.curve(to: point(-4, 5), controlPoint1: point(2, 5.5), controlPoint2: point(-2, 5.5))
            shape.line(to: point(-5, 6.6))
            shape.line(to: point(-10, 4))
            shape.curve(to: point(-7, -5), controlPoint1: point(-10, 0), controlPoint2: point(-9, -2))
            shape.close()
            NSColor.white.setFill()
            shape.fill()
            indigo.setFill()
            for x: CGFloat in [-4.6, 1.8] {
                let pupil = NSRect(origin: point(x, -1), size: NSSize(width: 2.9 * scale, height: 3.5 * scale))
                NSBezierPath(ovalIn: pupil).fill()
            }
            return true
        }
    }
}
