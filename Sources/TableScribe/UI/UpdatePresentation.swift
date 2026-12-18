import AppKit
import SwiftUI

struct PartyUpdateBanner: View {
    let release: UpdateRelease
    let later: () -> Void
    let details: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Text("Доступна версия \(release.version)")
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
                .help("Доступна версия \(release.version)")
            Spacer(minLength: 4)
            Button("Позже", action: later).buttonStyle(PartyUpdateButtonStyle(quiet: true))
            Button("Подробнее", action: details).buttonStyle(PartyUpdateButtonStyle())
        }
        .padding(.leading, 14)
        .padding(.trailing, 9)
        .frame(height: 46)
        .frame(maxWidth: 490)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(LinearGradient(colors: [Color(hex: 0x293932), Color(hex: 0x17241F)],
                                     startPoint: .top, endPoint: .bottom))
                .strokeBorder(Color(hex: 0x9A957F))
                .shadow(color: .black.opacity(0.45), radius: 6, y: 3)
        }
        .foregroundStyle(Color(hex: 0xF0EDE4))
    }
}

private struct PartyUpdateButtonStyle: ButtonStyle {
    var quiet = false
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .padding(.horizontal, 10)
            .frame(height: 29)
            .fixedSize(horizontal: true, vertical: false)
            .background {
                RoundedRectangle(cornerRadius: 5)
                    .fill(quiet ? .white.opacity(hovered ? 0.10 : 0) : .clear)
                    .overlay {
                        if !quiet {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(LinearGradient(
                                    colors: hovered ? [Color(hex: 0x47705E), Color(hex: 0x2D4D40)]
                                        : [Color(hex: 0x36574D), Color(hex: 0x213B32)],
                                    startPoint: .top, endPoint: .bottom
                                ))
                                .strokeBorder(Color(hex: 0x9D9986))
                        }
                    }
            }
            .contentShape(Rectangle())
            .offset(y: configuration.isPressed ? 1 : 0)
            .onHover { hovered = $0 }
    }
}

struct UpdatePanelContent: View {
    @ObservedObject var updates: UpdateCoordinator
    let partyStyle: Bool

    private var changelog: Bool { updates.presentation == .changelog }
    private var showNotes: Bool { changelog || updates.phase == .available }
    private var title: String {
        if changelog { return "Что нового в Table Scribe" }
        if updates.phase == .available && partyStyle { return "Обновление Table Scribe" }
        return updates.status
    }

    private var subtitle: String {
        if changelog { return "Установлена \(updates.installedVersion)" }
        switch updates.phase {
        case .idle, .current: return "TableScribe \(updates.installedVersion)"
        case .checking: return "Соединение с GitHub Releases."
        case .available:
            return "Установлена \(updates.installedVersion) · Доступна \(updates.release?.version ?? "")"
        case .checkFailed: return "GitHub Releases сейчас недоступен. Попробуйте ещё раз."
        case .waiting: return "TableScribe начнёт обновление после завершения текущей записи или обработки."
        case .downloading(let progress): return progress.map { "\(Int($0 * 100))%" } ?? ""
        case .preparing: return "Проверяю подпись и распаковываю обновление."
        case .installing: return "TableScribe перезапустится автоматически."
        case .installFailed:
            return "TableScribe \(updates.installedVersion) можно продолжать использовать. Попробуйте ещё раз."
        }
    }

    private var changelogText: String {
        guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        return formattedNotes(text.components(separatedBy: .newlines).dropFirst().joined(separator: "\n"))
    }

    private func formattedNotes(_ text: String) -> String {
        text.components(separatedBy: .newlines).map { line in
            if line.hasPrefix("### ") { return String(line.dropFirst(4)) }
            if line.hasPrefix("## ") { return String(line.dropFirst(3)) }
            if line.hasPrefix("- ") { return "•  " + line.dropFirst(2) }
            return line
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(partyStyle ? .custom("Cochin-Italic", size: 33) : .system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(partyStyle ? Color(hex: 0xC5C7BD) : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if showNotes { notes }
            if !changelog { progress }
            actions
        }
        .padding(19)
        .frame(maxWidth: 500, alignment: .leading)
        .foregroundStyle(partyStyle ? Color(hex: 0xF0EDE4) : .primary)
        .background {
            if partyStyle {
                RoundedRectangle(cornerRadius: 11)
                    .fill(LinearGradient(colors: [Color(hex: 0x27342F), Color(hex: 0x182420)],
                                         startPoint: .top, endPoint: .bottom))
                    .strokeBorder(Color(hex: 0x9A957F))
                    .shadow(color: .black.opacity(0.5), radius: 18, y: 10)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var notes: some View {
        let embedded = formattedNotes(updates.release?.notes ?? "")
        let text = changelog ? changelogText : embedded
        return ViewThatFits(in: .vertical) {
            notesText(text).fixedSize(horizontal: false, vertical: true)
            ScrollView { notesText(text) }
        }
        .frame(maxWidth: .infinity, maxHeight: 162, alignment: .topLeading)
        .background(partyStyle ? Color.black.opacity(0.14) : Color(nsColor: SettingsStyle.cardBackground),
                    in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(partyStyle ? Color.white.opacity(0.22) : Color(nsColor: SettingsStyle.cardBorder))
                .allowsHitTesting(false)
        }
    }

    private func notesText(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if !changelog, !text.isEmpty, let version = updates.release?.version {
                Text("Что нового в \(version)").fontWeight(.semibold)
            }
            Text(text.isEmpty ? "В этом релизе нет списка изменений." : text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.system(size: 13))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13)
        .padding(.vertical, 11)
    }

    @ViewBuilder private var progress: some View {
        switch updates.phase {
        case .downloading(let fraction):
            ProgressView(value: fraction)
                .progressViewStyle(.linear)
                .accessibilityLabel("Скачивание обновления")
        case .installing:
            ProgressView(value: 1.0)
                .progressViewStyle(.linear)
                .accessibilityLabel("Установка обновления")
        default: EmptyView()
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            Spacer()
            if changelog {
                closeButton("Закрыть")
            } else {
                switch updates.phase {
                case .available:
                    closeButton("Позже")
                    actionButton("Обновить", action: updates.install)
                case .checkFailed:
                    closeButton("Закрыть")
                    actionButton("Повторить") { updates.checkManually(fromMenu: updates.presentation == .menu) }
                case .installFailed:
                    closeButton("Закрыть")
                    actionButton("Повторить", action: updates.install)
                case .waiting: closeButton("Отменить обновление")
                case .downloading: closeButton("Отменить загрузку")
                case .preparing, .installing: EmptyView()
                default: closeButton("Закрыть")
                }
            }
        }
    }

    @ViewBuilder private func actionButton(_ title: String, action: @escaping () -> Void) -> some View {
        if partyStyle {
            Button(title, action: action).buttonStyle(PartyUpdateButtonStyle())
        } else {
            Button(title, action: action).buttonStyle(.borderedProminent)
        }
    }

    @ViewBuilder private func closeButton(_ title: String) -> some View {
        if partyStyle {
            Button(title, action: updates.closePresentation)
                .buttonStyle(PartyUpdateButtonStyle(quiet: true))
                .keyboardShortcut(.cancelAction)
        } else {
            Button(title, action: updates.closePresentation).keyboardShortcut(.cancelAction)
        }
    }
}

final class UpdatePanelWindow: NSWindowController, NSWindowDelegate {
    private let updates: UpdateCoordinator
    private let host: NSHostingView<UpdatePanelContent>

    init(updates: UpdateCoordinator) {
        self.updates = updates
        host = NSHostingView(rootView: UpdatePanelContent(updates: updates, partyStyle: false))
        host.sizingOptions = []
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 190),
                            styleMask: [.titled, .closable], backing: .buffered, defer: false)
        panel.title = "Обновление Table Scribe"
        panel.isReleasedWhenClosed = false
        panel.contentView = host
        super.init(window: panel)
        panel.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func refresh() {
        guard let window else { return }
        guard let presentation = updates.presentation, presentation != .launcher else {
            window.orderOut(nil)
            return
        }
        let wasVisible = window.isVisible
        host.rootView = UpdatePanelContent(updates: updates, partyStyle: false)
        // Keep the text column and controls at a stable width while download progress changes.
        let height: CGFloat
        if presentation == .changelog || updates.phase == .available { height = 263 }
        else { height = 144 }
        if window.contentView?.bounds.size.height != height {
            window.setContentSize(NSSize(width: 500, height: height))
        }
        window.title = presentation == .changelog ? "Что нового" : "Обновление Table Scribe"
        if !wasVisible {
            window.center()
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        updates.closePresentation()
        return false
    }
}
