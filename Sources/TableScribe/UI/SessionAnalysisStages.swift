import SwiftUI

extension SessionAnalysis.Status {
    func message(_ options: MarkdownArchive.Options) -> String {
        if needsPublication { return error ?? "Результаты готовы к сохранению." }
        if let error, error != "Не все этапы анализа завершены." { return error }
        if summaryReady && needsSpeech(options) {
            return "Разметка прервалась. Осталось реплик: \(max(0, total - completed))."
        }
        if needsSummary(options) && !needsSpeech(options) {
            return "Не удалось создать саммари." + (options.classifySpeech ? " Разметка реплик сохранена." : "")
        }
        return error ?? "Анализ не завершён."
    }
}

struct SessionAnalysisStages: View {
    let status: SessionAnalysis.Status
    let options: MarkdownArchive.Options
    @Environment(\.colorScheme) private var colorScheme
    private var accent: Color { colorScheme == .dark ? Color(hex: 0xa2d4b8) : Color(hex: 0x246b50) }

    private var warning: Color { Color(hex: colorScheme == .dark ? 0xffbf6c : 0xa25408) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if options.includeSummary {
                row("Саммари", value: status.summaryReady ? "Готово" : status.running ? "Готовим…" : "Ошибка",
                    done: status.summaryReady)
            }
            if options.classifySpeech {
                row("Разметка реплик",
                    value: status.completed == status.total ? "Готово" : "\(status.completed) из \(status.total)",
                    done: status.completed == status.total)
                if status.completed < status.total {
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.primary.opacity(0.13))
                            Capsule().fill(status.running ? accent : warning)
                                .frame(width: geometry.size.width * min(1, max(0, Double(status.completed) / Double(max(1, status.total)))))
                        }
                    }
                    .frame(height: 4)
                    .accessibilityLabel("Прогресс разметки")
                    .accessibilityValue("\(status.completed) из \(status.total)")
                }
            }
        }
        .font(.system(size: 13))
    }

    private func row(_ title: String, value: String, done: Bool) -> some View {
        HStack(spacing: 7) {
            if !done && status.running {
                ProgressView().controlSize(.small).scaleEffect(0.7).frame(width: 14, height: 14)
            } else {
                Image(systemName: done ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(done ? accent : warning)
                    .frame(width: 14)
            }
            Text(title)
            Spacer(minLength: 3)
            Text(value).font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(done ? accent : status.running ? Color.secondary : warning)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}


/// Identical action style in the terminal session screen and Chronicle.
struct SessionAnalysisButtonStyle: ButtonStyle {
    var prominent = true
    var height: CGFloat = 30
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let green = Color(hex: configuration.isPressed ? 0x19543c : hovered ? 0x358360 : 0x287150)
        let secondary = scheme == .dark ? Color(hex: 0x515151) : Color.white
        configuration.label
            .font(.system(size: height > 30 ? 13.5 : 12.5, weight: .medium))
            .foregroundStyle(!enabled ? Color.secondary : prominent ? .white : Color.primary)
            .padding(.horizontal, 12)
            .frame(minHeight: height)
            .background(enabled ? (prominent ? green : secondary) : Color.primary.opacity(0.09),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.13)) }
            .contentShape(RoundedRectangle(cornerRadius: 8))
            .onHover { hovered = $0 }
    }
}
