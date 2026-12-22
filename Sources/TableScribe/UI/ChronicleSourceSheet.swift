import SwiftUI

/// A horizontal flow of intrinsic-width numbered buttons. No empty grid cells.
struct ChronicleCitationLayout: Layout {
    let spacing: CGFloat

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, usedWidth: CGFloat = 0
        for item in subviews {
            let size = item.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            points.append(CGPoint(x: x, y: y))
            usedWidth = max(usedWidth, x + size.width)
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return (points, CGSize(width: usedWidth, height: y + rowHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let layout = arrange(subviews, width: bounds.width)
        for (index, item) in subviews.enumerated() {
            let point = layout.points[index]
            item.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y),
                       anchor: .topLeading, proposal: .unspecified)
        }
    }
}

struct ChronicleCitationButtonStyle: ButtonStyle {
    let accent: Color

    func makeBody(configuration: Configuration) -> some View {
        Highlight(label: configuration.label, pressed: configuration.isPressed, accent: accent)
    }

    private struct Highlight: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let accent: Color
        @State private var hovered = false

        var body: some View {
            label
                .background(accent.opacity(pressed ? 0.26 : hovered ? 0.13 : 0),
                            in: RoundedRectangle(cornerRadius: 4))
                .overlay {
                    if hovered || pressed {
                        RoundedRectangle(cornerRadius: 4).strokeBorder(accent.opacity(0.65))
                            .allowsHitTesting(false)
                    }
                }
                .onHover { hovered = $0 }
        }
    }
}

/// Constrain the height proposal without stretching a short quote to the cap.
private struct ChronicleSheetHeight: Layout {
    let limit: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        return content.sizeThatFits(ProposedViewSize(width: proposal.width, height: limit))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                             proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

/// A local bottom overlay. It owns its own scroll view, leaving the chat's
/// viewport, message identity and text selection independent of the quote.
struct ChronicleSourceSheet: View {
    let selection: ChronicleSourceBrowser.Selection
    let availableHeight: CGFloat
    let move: (Int) -> Void
    let close: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var closeFocused: Bool
    @GestureState private var dragOffset: CGFloat = 0

    private var accent: Color { colorScheme == .dark ? Color(hex: 0xa2d4b8) : Color(hex: 0x246b50) }
    private var surface: Color { colorScheme == .dark ? Color(hex: 0x303029) : .white }
    private var border: Color { Color.primary.opacity(0.10) }
    private var source: CampaignChronicle.Source { selection.source }
    private var maxHeight: CGFloat { min(376, max(230, availableHeight - 22)) }

    var body: some View {
        ChronicleSheetHeight(limit: maxHeight) {
            ViewThatFits(in: .vertical) {
                content(scroll: false)
                    .fixedSize(horizontal: false, vertical: true)
                content(scroll: true)
                    .frame(height: maxHeight)
            }
        }
        .frame(maxWidth: .infinity)
        .background(surface, in: UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18))
        .overlay {
            UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18).strokeBorder(border)
        }
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 18, topTrailingRadius: 18))
        .shadow(color: .black.opacity(0.23), radius: 12, x: 0, y: -3)
        .offset(y: dragOffset)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: dragOffset)
        .onAppear { closeFocused = true }
    }

    private func content(scroll: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Capsule()
                .fill(Color.secondary.opacity(0.55)).frame(width: 38, height: 4)
                .frame(maxWidth: .infinity).frame(height: 20)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 3)
                    .updating($dragOffset) { value, offset, _ in offset = max(0, value.translation.height) }
                    .onEnded { value in
                        if value.translation.height > 55 || value.predictedEndTranslation.height > 100 { close() }
                    })
                .accessibilityHidden(true)
            header
                .padding(.horizontal, 16)
                .padding(.bottom, 9)
            rule
            VStack(alignment: .leading, spacing: 7) {
                Text("Сессия \(source.session) · \(chronicleDate(source.date))")
                    .font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Label(source.speaker ?? "Фрагмент записи", systemImage: "person.crop.circle")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help(source.speaker ?? "Фрагмент записи")
            }
            .padding(.horizontal, 16).padding(.top, 13).padding(.bottom, 16)
            if scroll {
                ScrollView {
                    quoteText
                }
                .id(source.id)
                .padding(.horizontal, 16)
            } else {
                quoteText
                    .frame(minHeight: 62, alignment: .topLeading)
                    .padding(.horizontal, 16)
            }
            rule.padding(.top, 14)
            Button(action: close) {
                HStack(spacing: 8) {
                    Label("К ответу", systemImage: "chevron.down")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(accent)
                    Spacer()
                    Text("Esc").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(border) }
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .frame(height: 46)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private var quoteText: some View {
        Text(chronicleReadable(source.text))
            .font(.system(size: 14))
            .lineSpacing(4)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 14)
            .overlay(alignment: .leading) {
                Capsule().fill(accent.opacity(0.7)).frame(width: 2.5)
            }
    }

    private var rule: some View {
        Rectangle().fill(border).frame(height: 1).padding(.horizontal, 16)
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: "text.quote").font(.system(size: 15, weight: .semibold)).foregroundStyle(accent)
            Text("Источник \(selection.index + 1)").font(.system(size: 15, weight: .semibold)).lineLimit(1)
            Text("из \(selection.sources.count)").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).fixedSize()
            Spacer(minLength: 3)
            HStack(spacing: 4) {
                control("chevron.left", help: "Предыдущий источник", enabled: selection.canGoBack) { move(-1) }
                control("chevron.right", help: "Следующий источник", enabled: selection.canGoForward) { move(1) }
            }
            Rectangle().fill(border).frame(width: 1, height: 18).padding(.horizontal, 4)
            control("xmark", help: "Закрыть источник", enabled: true, rounded: true, action: close)
                .focused($closeFocused)
        }
        .frame(height: 26)
    }

    private func control(_ symbol: String, help: String, enabled: Bool, rounded: Bool = false,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold))
                .frame(width: 26, height: 26)
                .background(Color.primary.opacity(0.08),
                            in: RoundedRectangle(cornerRadius: rounded ? 13 : 7))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .help(help)
        .accessibilityLabel(help)
    }
}
