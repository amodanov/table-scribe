import AppKit

// MARK: - Оформление окна настроек
//
// Набор небольших компонентов для экранов настроек: карточки, строки,
// секции, боковой список и нижняя панель. Все цвета семантические,
// чтобы светлая и тёмная темы получались автоматически.

enum SettingsStyle {
    static let sidebarWidth: CGFloat = 236
    static let contentMaxWidth: CGFloat = 700
    static let pageInset: CGFloat = 24
    static let sectionSpacing: CGFloat = 22
    static let sectionTitleSpacing: CGFloat = 8
    static let cardCornerRadius: CGFloat = 10
    static let cardBorderWidth: CGFloat = 1
    static let tablePanelHeight: CGFloat = 32
    static let rowHorizontalInset: CGFloat = 16
    static let rowVerticalInset: CGFloat = 11
    static let controlSpacing: CGFloat = 8

    static var pageBackground: NSColor {
        NSColor(name: "SettingsPageBackground") { appearance in
            appearance.isDark ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.122, alpha: 1)
                              : NSColor(srgbRed: 0.984, green: 0.984, blue: 0.992, alpha: 1)
        }
    }

    static var cardBackground: NSColor {
        NSColor(name: "SettingsCardBackground") { appearance in
            appearance.isDark ? NSColor(srgbRed: 0.173, green: 0.173, blue: 0.180, alpha: 1)
                              : NSColor(srgbRed: 0.961, green: 0.961, blue: 0.969, alpha: 1)
        }
    }

    static var cardBorder: NSColor {
        NSColor(name: "SettingsCardBorder") { appearance in
            appearance.isDark ? NSColor(srgbRed: 72 / 255, green: 72 / 255, blue: 79 / 255, alpha: 1)
                              : NSColor(srgbRed: 217 / 255, green: 217 / 255, blue: 223 / 255, alpha: 1)
        }
    }

    static var rowSeparator: NSColor {
        NSColor(name: "SettingsRowSeparator") { appearance in
            appearance.isDark ? NSColor(white: 1, alpha: 0.10)
                              : NSColor(white: 0, alpha: 0.08)
        }
    }

    static let helpTitle = NSColor(name: "SettingsHelpTitle") { appearance in
        appearance.isDark ? NSColor(srgbRed: 244/255, green: 244/255, blue: 246/255, alpha: 1)
                          : NSColor(srgbRed: 32/255, green: 32/255, blue: 36/255, alpha: 1)
    }

    static let helpDetail = NSColor(name: "SettingsHelpDetail") { appearance in
        appearance.isDark ? NSColor(srgbRed: 182/255, green: 182/255, blue: 191/255, alpha: 1)
                          : NSColor(srgbRed: 100/255, green: 100/255, blue: 109/255, alpha: 1)
    }

    static let helpLink = NSColor(name: "SettingsHelpLink") { appearance in
        appearance.isDark ? NSColor(srgbRed: 109/255, green: 179/255, blue: 1, alpha: 1)
                          : NSColor(srgbRed: 0, green: 0.4, blue: 0.8, alpha: 1)
    }

    static var sidebarSelection: NSColor {
        NSColor(name: "SettingsSidebarSelection") { appearance in
            appearance.isDark ? NSColor(white: 1, alpha: 0.17)
                              : NSColor(white: 0, alpha: 0.11)
        }
    }

    static var sidebarHover: NSColor {
        NSColor(name: "SettingsSidebarHover") { appearance in
            NSColor(white: appearance.isDark ? 1 : 0, alpha: 0.05)
        }
    }

    static var iconHover: NSColor {
        NSColor(name: "SettingsIconHover") { appearance in
            NSColor(white: appearance.isDark ? 1 : 0, alpha: appearance.isDark ? 0.08 : 0.06)
        }
    }

    static var iconRest: NSColor {
        NSColor(srgbRed: 142 / 255, green: 142 / 255, blue: 147 / 255, alpha: 1)
    }

    static var iconActive: NSColor {
        NSColor(name: "SettingsIconActive") { appearance in
            appearance.isDark ? NSColor(srgbRed: 245 / 255, green: 245 / 255, blue: 247 / 255, alpha: 1)
                              : NSColor(srgbRed: 29 / 255, green: 29 / 255, blue: 31 / 255, alpha: 1)
        }
    }

    static var footerBackground: NSColor {
        NSColor(name: "SettingsFooterBackground") { appearance in
            appearance.isDark ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.122, alpha: 1)
                              : NSColor(srgbRed: 0.984, green: 0.984, blue: 0.992, alpha: 1)
        }
    }
}

private extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }
}

// MARK: - Текст

enum SettingsText {
    static func alertForm(width: CGFloat, rows: [NSView]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        rows.forEach { stack.addArrangedFullWidth($0) }

        // NSAlert uses the accessory's frame. Keep the stack's fitting width
        // (which can be just an empty text field) separate from the sheet width.
        let form = NSView(frame: NSRect(x: 0, y: 0, width: width, height: stack.fittingSize.height))
        stack.frame = form.bounds
        stack.autoresizingMask = [.width, .height]
        form.addSubview(stack)
        return form
    }

    static func pageTitle(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 22, weight: .semibold)
        field.textColor = .labelColor
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    static func pageSubtitle(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 12.5)
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    static func sectionTitle(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 13, weight: .semibold)
        field.textColor = .labelColor
        return field
    }

    static func rowTitle(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: 13)
        field.textColor = .labelColor
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    static func rowSubtitle(_ text: String, width: CGFloat = 430) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11.5)
        field.textColor = .secondaryLabelColor
        field.maximumNumberOfLines = 0
        field.preferredMaxLayoutWidth = width
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    static func footnote(_ text: String, width: CGFloat = 660, warning: Bool = false) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: 11)
        field.textColor = warning ? .systemOrange : .secondaryLabelColor
        field.maximumNumberOfLines = 0
        field.preferredMaxLayoutWidth = width
        return field
    }


    static func linkButton(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.isBordered = false
        button.contentTintColor = .controlAccentColor
        button.font = .systemFont(ofSize: 12.5)
        return button
    }

    static func destructiveButton(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = linkButton(title, target: target, action: action)
        button.contentTintColor = .systemRed
        return button
    }

    static func secondaryButton(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        return button
    }
}

// MARK: - Карточка

final class SettingsCard: NSStackView {
    private(set) var rowViews: [NSView] = []
    private let emphasized: Bool
    private let separatorHeight: CGFloat

    init(emphasized: Bool = false, separatorHeight: CGFloat = 0.5) {
        self.separatorHeight = separatorHeight
        self.emphasized = emphasized
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        wantsLayer = true
        layer?.cornerRadius = SettingsStyle.cardCornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = SettingsStyle.cardBorderWidth
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func addRow(_ row: NSView, separated: Bool = true) {
        if separated, !rowViews.isEmpty {
            let separator = SettingsSeparatorView(height: separatorHeight)
            addArrangedFullWidth(separator)
        }
        addArrangedFullWidth(row)
        rowViews.append(row)
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let accent = NSColor.controlAccentColor
            let background = SettingsStyle.cardBackground
            layer?.backgroundColor = (emphasized ? background.blended(withFraction: 0.12, of: accent) ?? background : background).cgColor
            layer?.borderColor = (emphasized ? accent : SettingsStyle.cardBorder).cgColor
        }
    }
}

final class SettingsSeparatorView: NSView {
    private let color: NSColor

    init(height: CGFloat = 0.5, color: NSColor = SettingsStyle.rowSeparator) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
        applyColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = color.cgColor
        }
    }
}

/// Иконка-действие без рамки кнопки с подсветкой при наведении.
final class SettingsIconButton: NSButton {
    private var hovered = false {
        didSet {
            contentTintColor = hovered ? SettingsStyle.iconActive : SettingsStyle.iconRest
            needsDisplay = true
        }
    }
    private var tracking: NSTrackingArea?
    private var scrollObserver: NSObjectProtocol?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeScroll()
        syncHover()
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false }

    private func observeScroll() {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
        guard let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
        ) { [weak self] _ in
            self?.syncHover()
        }
    }

    private func syncHover() {
        guard let window, isEnabled else {
            hovered = false
            return
        }
        hovered = bounds.contains(convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovered, isEnabled {
            SettingsStyle.iconHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        }
        super.draw(dirtyRect)
    }
}

/// Строка карточки: заголовок, пояснение и контрол справа.
final class SettingsRow: NSView {
    private let stack = NSStackView()

    init(title: String,
         subtitle: String? = nil,
         subtitleView: NSView? = nil,
         leading: NSView? = nil,
         trailing: [NSView] = [],
         subtitleWidth: CGFloat = 430,
         verticalInset: CGFloat = SettingsStyle.rowVerticalInset) {
        super.init(frame: .zero)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: verticalInset),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalInset),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SettingsStyle.rowHorizontalInset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SettingsStyle.rowHorizontalInset)
        ])

        if let leading {
            leading.setContentHuggingPriority(.required, for: .horizontal)
            stack.addArrangedSubview(leading)
        }

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleField = SettingsText.rowTitle(title)
        textStack.addArrangedSubview(titleField)
        if let subtitle {
            let subtitleField = SettingsText.rowSubtitle(subtitle, width: subtitleWidth)
            subtitleField.translatesAutoresizingMaskIntoConstraints = false
            subtitleField.widthAnchor.constraint(equalToConstant: subtitleWidth).isActive = true
            textStack.addArrangedSubview(subtitleField)
        }
        if let subtitleView {
            subtitleView.translatesAutoresizingMaskIntoConstraints = false
            subtitleView.widthAnchor.constraint(equalToConstant: subtitleWidth).isActive = true
            if let field = subtitleView as? NSTextField {
                field.preferredMaxLayoutWidth = subtitleWidth
            }
            textStack.addArrangedSubview(subtitleView)
        }
        stack.addArrangedSubview(textStack)

        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        stack.addArrangedSubview(spacer)

        if !trailing.isEmpty {
            let trailingStack = NSStackView(views: trailing)
            trailingStack.orientation = .horizontal
            trailingStack.alignment = .centerY
            trailingStack.spacing = SettingsStyle.controlSpacing
            trailingStack.setContentHuggingPriority(.required, for: .horizontal)
            trailingStack.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addArrangedSubview(trailingStack)
        }

        // Контролы без собственной подписи связываются с заголовком строки.
        for control in trailing {
            guard control is NSSwitch || control is NSPopUpButton
                    || control is NSSlider || control is NSTextField
                    || control is NSStepper else { continue }
            control.setAccessibilityTitleUIElement(titleField)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Строка с произвольным содержимым (например, полем промпта или загрузкой).
final class SettingsContentRow: NSView {
    init(_ content: NSView,
         verticalInset: CGFloat = 10,
         horizontalInset: CGFloat = SettingsStyle.rowHorizontalInset) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: verticalInset),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalInset),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalInset)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Секция: заголовок, необязательное пояснение и карточка.
final class SettingsSection: NSStackView {
    init(title: String, note: String? = nil, card: NSView) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = SettingsStyle.sectionTitleSpacing

        addArrangedFullWidth(SettingsText.sectionTitle(title))
        if let note {
            let noteField = SettingsText.footnote(note)
            noteField.textColor = .secondaryLabelColor
            addArrangedFullWidth(noteField)
        }
        addArrangedFullWidth(card)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Общие состояния указателя для заголовков и текстовых ссылок.
class SettingsHoverButton: NSButton {
    private var tracking: NSTrackingArea?
    private(set) var hovered = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { setHover(true) }
    override func mouseExited(with event: NSEvent) { setHover(false) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { setHover(false) }
    }

    private func setHover(_ value: Bool) {
        guard hovered != value else { return }
        hovered = value
        needsDisplay = true
    }
}

final class SettingsExternalLink: SettingsHoverButton {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard hovered, isEnabled else { return }
        SettingsStyle.helpLink.setFill()
        let titleBounds = cell?.titleRect(forBounds: bounds) ?? bounds
        NSRect(x: titleBounds.minX, y: isFlipped ? titleBounds.maxY - 1 : titleBounds.minY,
               width: titleBounds.width, height: 1).fill()
    }
}

/// Заголовок занимает всю ширину карточки, включая область стрелки.
private final class DisclosureButton: SettingsHoverButton {
    static let textInset = SettingsStyle.rowHorizontalInset + 13 + SettingsStyle.controlSpacing
    private let chevron = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 4.75, y: 3))
        path.addLine(to: CGPoint(x: 8.25, y: 6.5))
        path.addLine(to: CGPoint(x: 4.75, y: 10))
        chevron.path = path
        chevron.bounds = CGRect(x: 0, y: 0, width: 13, height: 13)
        chevron.position = CGPoint(x: SettingsStyle.rowHorizontalInset + 6.5, y: 20)
        chevron.fillColor = nil
        chevron.lineCap = .round
        chevron.lineJoin = .round
        chevron.lineWidth = 1.4
        layer?.addSublayer(chevron)
        updateArrowColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateArrowColor()
    }

    private func updateArrowColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            chevron.strokeColor = SettingsStyle.helpDetail.cgColor
        }
    }

    func rotateArrow(expanded: Bool, duration: TimeInterval) {
        let angle = expanded ? (isFlipped ? CGFloat.pi / 2 : -CGFloat.pi / 2) : 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if duration > 0 {
            let rotation = CABasicAnimation(keyPath: "transform.rotation.z")
            rotation.fromValue = (chevron.presentation() ?? chevron).value(forKeyPath: "transform.rotation.z")
            rotation.toValue = angle
            rotation.duration = duration
            rotation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            chevron.add(rotation, forKey: "rotation")
        }
        chevron.setAffineTransform(CGAffineTransform(rotationAngle: angle))
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted || hovered {
            (isHighlighted ? SettingsStyle.sidebarSelection : SettingsStyle.sidebarHover).setFill()
            bounds.fill()
        }
        let caption = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: SettingsStyle.helpTitle,
        ])
        caption.draw(at: NSPoint(x: Self.textInset, y: floor(bounds.midY - caption.size().height / 2)))
    }
}

/// Раскрывающийся блок для второстепенных настроек.
final class SettingsDisclosure: NSView {
    private static let contentVerticalInset: CGFloat = 12
    private let toggle = DisclosureButton()
    private let content = NSStackView()
    private var expanded = false
    private lazy var collapsedBottom = bottomAnchor.constraint(equalTo: toggle.bottomAnchor)
    private lazy var expandedBottom = bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: Self.contentVerticalInset)

    init(title: String, content views: [NSView]) {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        toggle.title = title
        toggle.isBordered = false
        toggle.setButtonType(.momentaryChange)
        toggle.target = self
        toggle.action = #selector(toggleExpanded)
        toggle.setAccessibilityRole(.disclosureTriangle)
        toggle.setAccessibilityLabel(title)
        toggle.setAccessibilityExpanded(false)
        toggle.translatesAutoresizingMaskIntoConstraints = false
        addSubview(toggle)

        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 6
        content.translatesAutoresizingMaskIntoConstraints = false
        views.forEach { content.addArrangedFullWidth($0) }
        content.isHidden = true
        addSubview(content)

        NSLayoutConstraint.activate([
            toggle.topAnchor.constraint(equalTo: topAnchor),
            toggle.leadingAnchor.constraint(equalTo: leadingAnchor),
            toggle.trailingAnchor.constraint(equalTo: trailingAnchor),
            toggle.heightAnchor.constraint(equalToConstant: 40),
            content.topAnchor.constraint(equalTo: toggle.bottomAnchor, constant: Self.contentVerticalInset),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DisclosureButton.textInset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SettingsStyle.rowHorizontalInset),
            collapsedBottom
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggleExpanded() {
        let document = enclosingScrollView?.documentView ?? superview
        document?.layoutSubtreeIfNeeded()
        expanded.toggle()
        toggle.setAccessibilityExpanded(expanded)
        if expanded { content.isHidden = false }
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && window?.isVisible == true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animate ? 0.18 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = animate
            (expanded ? collapsedBottom : expandedBottom).isActive = false
            (expanded ? expandedBottom : collapsedBottom).isActive = true
            toggle.rotateArrow(expanded: expanded, duration: context.duration)
            document?.layoutSubtreeIfNeeded()
        } completionHandler: { [weak self] in
            guard let self, !self.expanded else { return }
            self.content.isHidden = true
        }
    }
}

// MARK: - Боковой список

final class SettingsSidebarItem: NSButton {
    let pageID: String
    var onMove: ((Int) -> Void)?
    private var hovered = false
    private var trackingAreaRef: NSTrackingArea?

    var isSelectedPage = false {
        didSet { applyBackground() }
    }

    init(pageID: String, title: String, symbol: String, color: NSColor) {
        self.pageID = pageID
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryChange)
        alignment = .left
        font = .systemFont(ofSize: 13)
        self.image = SettingsSidebarItem.icon(symbol: symbol, color: color)
        imagePosition = .imageLeading
        imageHugsTitle = true
        imageScaling = .scaleProportionallyDown
        contentTintColor = .labelColor
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 30).isActive = true
        focusRingType = .exterior
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        setAccessibilityLabel(title)
        setAccessibilityRole(.radioButton)
        applyBackground()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func icon(symbol: String, color: NSColor) -> NSImage? {
        let leading: CGFloat = 9
        let iconSize: CGFloat = 20
        // NSButton добавляет 2 pt между изображением и подписью.
        let trailing: CGFloat = 6
        let size = NSSize(width: leading + iconSize + trailing, height: iconSize)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            let square = NSRect(x: rect.minX + leading, y: rect.minY,
                                width: iconSize, height: iconSize)
            if symbol == "discord" {
                DiscordSetupPage.mark(size: iconSize).draw(in: square)
                return true
            }
            NSBezierPath(roundedRect: square, xRadius: 5, yRadius: 5).fill()
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.white])) {
                glyph.isTemplate = false
                glyph.draw(in: NSRect(x: square.minX + 4, y: square.minY + 4, width: 12, height: 12))
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: onMove?(1)
        case 126: onMove?(-1)
        default: super.keyDown(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackground()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        applyBackground()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        applyBackground()
    }

    private func applyBackground() {
        layer?.backgroundColor = isSelectedPage
            ? SettingsStyle.sidebarSelection.cgColor
            : (hovered ? SettingsStyle.sidebarHover.cgColor : NSColor.clear.cgColor)
        setAccessibilitySelected(isSelectedPage)
    }
}

final class SettingsSidebar: NSView {
    typealias Section = (title: String, items: [(String, String, String, NSColor)])
    private struct Group {
        let title: String
        let label: NSTextField
        let items: [SettingsSidebarItem]
    }

    private let search = NSSearchField()
    private let stack = NSStackView()
    private let emptyLabel = SettingsText.footnote("Ничего не найдено")
    private var groups: [Group] = []
    private var items: [SettingsSidebarItem] = []
    private(set) var selectedID: String?

    var onSelect: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
    }

    init(sections: [Section]) {
        super.init(frame: .zero)
        build(sections: sections)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build(sections: [Section]? = nil) {
        let effect = NSVisualEffectView()
        effect.material = .sidebar
        effect.blendingMode = .behindWindow
        effect.state = .followsWindowActiveState
        effect.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effect)
        NSLayoutConstraint.activate([
            effect.topAnchor.constraint(equalTo: topAnchor),
            effect.leadingAnchor.constraint(equalTo: leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: trailingAnchor),
            effect.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        search.placeholderString = "Поиск"
        search.controlSize = .large
        search.font = .systemFont(ofSize: 12.5)
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        search.translatesAutoresizingMaskIntoConstraints = false
        addSubview(search)
        search.isHidden = sections != nil

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            search.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            search.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            search.heightAnchor.constraint(equalToConstant: 32),

            stack.topAnchor.constraint(equalTo: sections == nil ? search.bottomAnchor : topAnchor, constant: sections == nil ? 14 : 22),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),

            emptyLabel.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 10),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])

        if let sections {
            for section in sections { addGroup(title: section.title, items: section.items) }
            return
        }
        addGroup(title: "ОБЩИЕ", items: [
            ("general", "Основные", "gearshape.fill", NSColor.systemGray),
            ("discord", "Discord", "discord", NSColor.systemIndigo)
        ])
        addGroup(title: "УПРАВЛЕНИЕ КОМПАНИЯМИ", items: [
            ("campaigns", "Компании", "calendar", NSColor.systemIndigo)
        ])
        addGroup(title: "ПЕРСОНАЖИ", items: [
            ("characters", "Список персонажей", "person.2.fill", NSColor.systemIndigo),
            ("p2c", "Ассоциации P2C", "link", NSColor.systemIndigo)
        ])
        addGroup(title: "AI", items: [
            ("models", "Распознавание", "waveform", NSColor.systemPurple),
            ("providers", "Провайдеры", "sparkles", NSColor.systemPurple),
            ("campaign-analysis", "Анализ компании", "book", NSColor.systemPurple),
            ("party-analysis", "Анализ сессии", "text.magnifyingglass", NSColor.systemPurple)
        ])
    }

    private func addGroup(title: String, items definitions: [(String, String, String, NSColor)]) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = .secondaryLabelColor
        stack.addArrangedSubview(label)

        let groupItems = definitions.map { definition -> SettingsSidebarItem in
            let item = SettingsSidebarItem(pageID: definition.0,
                                           title: definition.1,
                                           symbol: definition.2,
                                           color: definition.3)
            item.target = self
            item.action = #selector(itemPressed(_:))
            item.onMove = { [weak self, weak item] delta in
                guard let self, let item else { return }
                self.moveSelection(from: item, delta: delta)
            }
            stack.addArrangedFullWidth(item)
            items.append(item)
            return item
        }
        // Отступ между группами.
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.heightAnchor.constraint(equalToConstant: 9).isActive = true
        stack.addArrangedSubview(spacer)
        groups.append(Group(title: title, label: label, items: groupItems))
    }

    @objc private func itemPressed(_ sender: SettingsSidebarItem) {
        onSelect?(sender.pageID)
    }

    private func moveSelection(from item: SettingsSidebarItem, delta: Int) {
        let visible = items.filter { !$0.isHidden }
        guard !visible.isEmpty else { return }
        let current = visible.firstIndex { $0 === item } ?? 0
        let next = min(max(current + delta, 0), visible.count - 1)
        let target = visible[next]
        target.performClick(nil)
        window?.makeFirstResponder(target)
    }

    func select(_ id: String) {
        selectedID = id
        items.forEach { $0.isSelectedPage = $0.pageID == id }
    }

    @objc private func searchChanged() {
        applyFilter(search.stringValue)
    }

    func applyFilter(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var visibleCount = 0
        for group in groups {
            var groupVisible = false
            for item in group.items {
                let matches = query.isEmpty || item.title.lowercased().contains(query)
                item.isHidden = !matches
                if matches { groupVisible = true; visibleCount += 1 }
            }
            group.label.isHidden = !groupVisible
        }
        emptyLabel.isHidden = visibleCount > 0
    }
}

// MARK: - Нижняя панель

final class SettingsFooter: NSView {
    let resetButton: NSButton
    let cancelButton: NSButton
    let saveButton: NSButton
    let dirtyLabel: NSTextField
    private let separator = NSView()

    override init(frame: NSRect) {
        resetButton = SettingsText.secondaryButton("Сбросить раздел…", target: nil, action: nil)
        resetButton.isBordered = false
        resetButton.contentTintColor = .secondaryLabelColor
        cancelButton = NSButton(title: "Отмена", target: nil, action: nil)
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        saveButton = NSButton(title: "Сохранить", target: nil, action: nil)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        dirtyLabel = NSTextField(labelWithString: "Есть изменения")
        super.init(frame: frame)

        wantsLayer = true
        applyColors()

        separator.wantsLayer = true
        separator.layer?.backgroundColor = SettingsStyle.rowSeparator.cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        dirtyLabel.font = .systemFont(ofSize: 11)
        dirtyLabel.textColor = .secondaryLabelColor
        dirtyLabel.isHidden = true

        let stack = NSStackView(views: [resetButton, dirtyLabel, NSView(), cancelButton, saveButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.setCustomSpacing(14, after: resetButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        (stack.arrangedSubviews[2]).setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: 0.5),

            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
        separator.layer?.backgroundColor = SettingsStyle.rowSeparator.cgColor
    }

    private func applyColors() {
        layer?.backgroundColor = SettingsStyle.footerBackground.cgColor
    }
}


extension NSStackView {
    /// Добавляет элемент и растягивает его на всю ширину стека.
    func addArrangedFullWidth(_ view: NSView) {
        addArrangedSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}

// MARK: - Табличные данные

private final class SettingsTableHeaderView: NSTableHeaderView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        SettingsStyle.cardBackground.setFill()
        dirtyRect.fill()
        guard let tableView else { return }

        for (index, column) in tableView.tableColumns.enumerated() {
            let rect = headerRect(ofColumn: index)
            if rect.intersects(dirtyRect) {
                let title = column.headerCell.attributedStringValue
                let height = ceil(title.size().height)
                let inset = column.headerCell.alignment == .center ? 8 : SettingsStyle.rowHorizontalInset
                let titleRect = NSRect(x: rect.minX + inset, y: floor(rect.midY - height / 2),
                                       width: rect.width - 2 * inset, height: height)
                title.draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                if index < tableView.numberOfColumns - 1 {
                    SettingsStyle.rowSeparator.setFill()
                    NSRect(x: rect.maxX - 0.5, y: rect.minY + 5, width: 0.5, height: rect.height - 10).fill()
                }
            }
        }
        SettingsStyle.cardBorder.setFill()
        NSRect(x: bounds.minX, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

final class SettingsDataTable: NSView, NSTableViewDataSource, NSTableViewDelegate {
    struct Column {
        let id: String
        let title: String
        var width: CGFloat = 120
        var fixed = false
        var headerAlignment: NSTextAlignment = .left
    }

    enum CellLayout { case fill, leading, trailing }

    var onSelectionChanged: (() -> Void)?
    let table = NSTableView()
    private let count = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private var rows: [[NSView]] = []
    private var rowHeights: [CGFloat] = []

    init(_ title: String, columns: [Column], rowHeight: CGFloat = 28, height: CGFloat? = 220,
         actions: [NSButton] = [], empty: String = "Нет записей") {
        super.init(frame: .zero)
        table.setAccessibilityLabel(title)
        table.style = .plain
        table.backgroundColor = .controlBackgroundColor
        table.usesAlternatingRowBackgroundColors = true
        table.gridStyleMask = []
        table.allowsColumnReordering = false
        table.rowHeight = rowHeight
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = SettingsTableHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: SettingsStyle.tablePanelHeight))
        for value in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(value.id))
            column.title = value.title
            column.headerCell.alignment = value.headerAlignment
            column.width = value.width
            column.minWidth = value.fixed ? value.width : 90
            column.maxWidth = value.fixed ? value.width : 1000
            column.resizingMask = value.fixed ? [] : [.autoresizingMask, .userResizingMask]
            table.addTableColumn(column)
        }

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        if let height { scroll.heightAnchor.constraint(equalToConstant: height).isActive = true }

        emptyLabel.stringValue = empty
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: scroll.leadingAnchor, constant: 8),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor, constant: -8)
        ])

        count.font = .systemFont(ofSize: 11)
        count.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let footer = NSStackView(views: actions + [spacer, count])
        footer.alignment = .centerY
        footer.spacing = 7
        let card = SettingsCard()
        card.addRow(scroll)
        let footerRow = SettingsContentRow(footer, verticalInset: 4)
        footerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: SettingsStyle.tablePanelHeight - 1).isActive = true
        card.addRow(SettingsSeparatorView(height: 1, color: SettingsStyle.cardBorder), separated: false)
        card.addRow(footerRow, separated: false)
        addSubview(card)
        card.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        table.sizeToFit()
    }

    func showCount(_ total: Int, visible: Int? = nil, empty: String? = nil) {
        count.stringValue = "Всего: \(total)"
        emptyLabel.isHidden = (visible ?? total) > 0
        if let empty { emptyLabel.stringValue = empty }
    }

    func showRows(_ rows: [[NSView]], heights: [CGFloat] = []) {
        self.rows = rows
        rowHeights = heights
        table.dataSource = self
        table.delegate = self
        table.reloadData()
        showCount(rows.count)
    }

    func tableViewSelectionDidChange(_ notification: Notification) { onSelectionChanged?() }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        rowHeights.indices.contains(row) ? rowHeights[row] : tableView.rowHeight
    }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, let index = tableView.tableColumns.firstIndex(of: column),
              rows.indices.contains(row), rows[row].indices.contains(index) else { return nil }
        return rows[row][index]
    }

    static func searchField(_ placeholder: String, delegate: NSSearchFieldDelegate) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        field.delegate = delegate
        field.sendsSearchStringImmediately = true
        return field
    }

    static func toolbar(_ search: NSSearchField, actions: [NSButton] = []) -> NSStackView {
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for button in actions {
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let row = NSStackView(views: [search] + actions)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    static func section(_ search: NSSearchField, grid: SettingsDataTable, actions: [NSButton] = []) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.addArrangedFullWidth(toolbar(search, actions: actions))
        stack.addArrangedFullWidth(grid)
        return stack
    }

    static func matches(_ query: String, in values: String...) -> Bool {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty || values.contains { $0.localizedCaseInsensitiveContains(query) }
    }

    static func iconButton(_ symbol: String, _ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.widthAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    static func padded(_ view: NSView, layout: CellLayout = .fill) -> NSView {
        let cell = NSTableCellView()
        cell.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        let inset = SettingsStyle.rowHorizontalInset
        var constraints = [view.centerYAnchor.constraint(equalTo: cell.centerYAnchor)]
        if layout != .trailing {
            constraints.append(view.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset))
        }
        if layout != .leading {
            constraints.append(view.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -inset))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }

    static func label(_ text: String, secondary: Bool = false, alignment: NSTextAlignment = .left) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = .systemFont(ofSize: secondary ? 11 : 13)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.toolTip = text
        return field
    }
}
