import AppKit

final class DebugPromptsView: NSView {
    private struct Prompt {
        let title: String
        let detail: String
        var text: String
    }

    private var prompts = [
        Prompt(title: "Саммари сессии",
               detail: "Саммари из расшифровки сессии или объединённых промежуточных заметок.",
               text: MarkdownArchiveAnalysis.summaryPrompt),
        Prompt(title: "Разметка реплик",
               detail: "Размечает пачку реплик и возвращает категории и текст фрагментов.",
               text: MarkdownArchiveAnalysis.speechPrompt),
        Prompt(title: "Саммари фрагмента сессии",
               detail: "Используется, когда расшифровка целиком превышает контекст модели.",
               text: MarkdownArchiveAnalysis.fragmentPrompt),
        Prompt(title: "Проверка провайдера",
               detail: "Промпт саммари для тестовой фразы. Следом проверяется «Разметка реплик».",
               text: MarkdownArchiveAnalysis.partySummaryPrompt),
        Prompt(title: "Летописец",
               detail: "Поиск по хронике выбранной кампании. Вопрос и записи передаются отдельно.",
               text: CampaignChronicle.prompt),
        Prompt(title: "Словарь",
               detail: "Термины из настроек распознавания в формате, который TableScribe передаёт Whisper.",
               text: "")
    ]
    private var selection = 0
    private var buttons: [NSButton] = []
    private let title = SettingsText.sectionTitle("")
    private let detail = SettingsText.rowSubtitle("")
    private let scroll = NSTextView.scrollableTextView()
    private let empty = SettingsText.rowSubtitle("Словарь пуст.")
    private let divider = NSBox()

    private lazy var copyButton = SettingsText.secondaryButton("Скопировать", target: self, action: #selector(copyPrompt))
    private var textView: NSTextView { scroll.documentView as! NSTextView }

    init() {
        super.init(frame: .zero)
        build()
        selectPrompt(0)
    }

    required init?(coder: NSCoder) { fatalError() }

    func refreshSettings() {
        let settings = SettingsStore.load()
        let previous = prompts[selection].text
        let dictionary = prompts.count - 1
        prompts[dictionary].text = SpeechVocabulary.prompt(settings.speechVocabulary)
        prompts[dictionary - 1].text = settings.chronicleProvider?.kind == .chatgpt ? CodexArchive.prompt : CampaignChronicle.prompt
        if previous != prompts[selection].text { selectPrompt(selection) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSelection()
    }

    private func build() {
        let list = NSStackView()
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 0
        list.edgeInsets = NSEdgeInsets(top: 14, left: 0, bottom: 10, right: 0)

        for (index, prompt) in prompts.enumerated() {
            if index == 0 || index == prompts.count - 1 {
                let heading = SettingsText.rowSubtitle(index == 0 ? "Анализ сессии" : "Распознавание")
                heading.font = .systemFont(ofSize: 10.5, weight: .semibold)
                let row = SettingsContentRow(heading, verticalInset: 4, horizontalInset: 9)
                if index > 0 { list.setCustomSpacing(13, after: buttons[index - 1]) }
                list.addArrangedFullWidth(row)
            }
            let button = NSButton(title: "", target: self, action: #selector(promptPressed(_:)))
            button.isBordered = false
            button.alignment = .left
            button.focusRingType = .exterior
            button.setButtonType(.momentaryChange)
            button.tag = index
            button.wantsLayer = true
            button.layer?.cornerRadius = 6
            button.setAccessibilityLabel(prompt.title)
            button.setAccessibilityRole(.radioButton)
            list.addArrangedFullWidth(button)
            button.heightAnchor.constraint(equalToConstant: 29).isActive = true
            buttons.append(button)
        }
        let catalog = NSView()
        catalog.addSubview(list)
        list.translatesAutoresizingMaskIntoConstraints = false

        let headerText = NSStackView(views: [title, detail])
        headerText.orientation = .vertical
        headerText.alignment = .leading
        headerText.spacing = 4
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        copyButton.setContentHuggingPriority(.required, for: .horizontal)
        copyButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        let headerContent = NSStackView(views: [headerText, copyButton])
        headerContent.spacing = 12
        headerContent.alignment = .top
        headerContent.distribution = .fill
        let header = SettingsContentRow(headerContent, verticalInset: 12, horizontalInset: 15)
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: 65).isActive = true

        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.textContainerInset = NSSize(width: 11, height: 14)
        textView.setAccessibilityLabel("Текст промпта")
        empty.setContentHuggingPriority(.required, for: .vertical)

        let document = NSView()
        for view in [scroll, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            document.addSubview(view)
        }
        let reader = SettingsCard()
        reader.addRow(header)
        reader.addRow(document)

        divider.boxType = .separator
        let card = SettingsCard()
        let split = NSView()
        for column in [catalog, divider, reader] {
            column.translatesAutoresizingMaskIntoConstraints = false
            split.addSubview(column)
            NSLayoutConstraint.activate([
                column.topAnchor.constraint(equalTo: split.topAnchor),
                column.bottomAnchor.constraint(equalTo: split.bottomAnchor)
            ])
        }
        card.addRow(split, separated: false)
        addSubview(card)
        card.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor),
            list.topAnchor.constraint(equalTo: catalog.topAnchor),
            list.leadingAnchor.constraint(equalTo: catalog.leadingAnchor, constant: 9),
            list.trailingAnchor.constraint(equalTo: catalog.trailingAnchor, constant: -9),
            list.bottomAnchor.constraint(lessThanOrEqualTo: catalog.bottomAnchor),
            catalog.leadingAnchor.constraint(equalTo: split.leadingAnchor),
            catalog.widthAnchor.constraint(equalToConstant: 235),
            divider.leadingAnchor.constraint(equalTo: catalog.trailingAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            reader.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            reader.trailingAnchor.constraint(equalTo: split.trailingAnchor),
            scroll.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: document.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: document.bottomAnchor),
            empty.topAnchor.constraint(equalTo: document.topAnchor, constant: 18),
            empty.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 16),
            empty.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -16)
        ])
        reader.layer?.cornerRadius = 0
        reader.layer?.borderWidth = 0
    }

    @objc private func promptPressed(_ sender: NSButton) { selectPrompt(sender.tag) }

    private func selectPrompt(_ index: Int) {
        selection = index
        let prompt = prompts[index]
        title.stringValue = prompt.title
        detail.stringValue = prompt.detail
        textView.string = prompt.text
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.scrollToBeginningOfDocument(nil)
        scroll.isHidden = prompt.text.isEmpty
        empty.isHidden = !prompt.text.isEmpty
        copyButton.isEnabled = !prompt.text.isEmpty
        copyButton.title = "Скопировать"
        updateSelection()
    }

    private func updateSelection() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (index, button) in buttons.enumerated() {
                let selected = index == selection
                button.attributedTitle = NSAttributedString(string: "  " + prompts[index].title, attributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: selected ? .semibold : .regular),
                    .foregroundColor: NSColor.labelColor
                ])
                button.layer?.backgroundColor = selected ? SettingsStyle.sidebarSelection.cgColor : NSColor.clear.cgColor
                button.setAccessibilitySelected(selected)
            }
        }
    }

    @objc private func copyPrompt() {
        let value = prompts[selection].text
        guard !value.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        if pasteboard.setString(value, forType: .string) { copyButton.title = "Скопировано" }
    }
}
