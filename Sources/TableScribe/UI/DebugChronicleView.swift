import AppKit
import Combine

final class DebugChronicleView: NSStackView {
    private let state = value()
    private let timestamp = SettingsText.rowSubtitle("")
    private let connection = value()
    private let elapsed = value()
    private let sessions = value()
    private let calls = value()
    private let fragments = value()
    private let volume = value()
    private let sources = value()
    private var updates: AnyCancellable?
    private var timer: AnyCancellable?

    private static func value() -> NSTextField {
        let label = NSTextField(labelWithString: "—")
        label.textColor = .secondaryLabelColor
        label.font = .systemFont(ofSize: 13, weight: .medium)
        return label
    }

    init(diagnostics: ChronicleDiagnostics) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = SettingsStyle.sectionSpacing
        let request = SettingsCard()
        request.addRow(SettingsRow(title: "Состояние", subtitleView: timestamp, trailing: [state]))
        request.addRow(SettingsRow(title: "Подключение", trailing: [connection]))
        request.addRow(SettingsRow(title: "Время поиска", trailing: [elapsed]))
        addArrangedFullWidth(SettingsSection(title: "Последний запрос", card: request))
        let search = SettingsCard()
        search.addRow(SettingsRow(title: "Сессий в хронике", trailing: [sessions]))
        search.addRow(SettingsRow(title: "Вызовы инструментов", subtitle: "Локальный поиск и чтение соседних реплик.",
                                  trailing: [calls]))
        search.addRow(SettingsRow(title: "Уникальных фрагментов", trailing: [fragments]))
        search.addRow(SettingsRow(title: "Объём результатов поиска", subtitle: "До отправки модели, без повторов истории запросов.",
                                  trailing: [volume]))
        search.addRow(SettingsRow(title: "Источников в ответе", trailing: [sources]))
        addArrangedFullWidth(SettingsSection(title: "Объём поиска", card: search))
        updates = diagnostics.$last.sink { [weak self] in self?.displaySnapshot($0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func decimal(_ value: Double) -> String {
        String(format: "%.1f", locale: Locale(identifier: "ru_RU"), value)
    }

    private func displaySnapshot(_ snapshot: ChronicleDiagnostics.Snapshot?) {
        timer = nil
        state.textColor = .secondaryLabelColor
        guard let snapshot else {
            state.stringValue = "Запросов ещё не было"
            timestamp.stringValue = "Задайте вопрос на вкладке «Летописец»."
            return
        }
        let date = DateFormatter()
        date.locale = Locale(identifier: "ru_RU")
        date.dateFormat = Calendar.current.isDateInToday(snapshot.date) ? "'Сегодня,' HH:mm" : "d MMM yyyy, HH:mm"
        timestamp.stringValue = date.string(from: snapshot.date)
        switch snapshot.kind {
        case .chatgpt: connection.stringValue = "Codex · ChatGPT"
        case .opencode: connection.stringValue = "OpenCode"
        case .openai: connection.stringValue = "OpenAI-совместимый"
        case .anthropic: connection.stringValue = "Anthropic-совместимый"
        }
        let maximum = snapshot.kind == .chatgpt ? ChronicleSearch.maxCalls : ChronicleAgent.maxSteps
        sessions.stringValue = snapshot.sessions.map(String.init) ?? "—"
        calls.stringValue = "\(snapshot.metrics.calls) из \(maximum)"
        fragments.stringValue = String(snapshot.metrics.fragments)
        volume.stringValue = snapshot.outcome == .searching ? "—" : decimal(Double(snapshot.metrics.bytes) / 1000) + " КБ"
        sources.stringValue = snapshot.sources.map(String.init) ?? "—"
        elapsed.stringValue = decimal(snapshot.elapsed) + " с"
        state.textColor = .systemOrange
        switch snapshot.outcome {
        case .searching:
            state.stringValue = "Ищу в хронике…"
            state.textColor = .secondaryLabelColor
            timer = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect().sink { [weak self] _ in
                guard let self else { return }
                self.elapsed.stringValue = self.decimal(snapshot.elapsed) + " с"
            }
        case .answered:
            state.stringValue = snapshot.metrics.correction == nil ? "Ответ получен" : "Ответ исправлен"
            state.textColor = .systemGreen
        case .partial: state.stringValue = "Часть фактов отклонена"
        case .missing:
            state.stringValue = "Сведения не найдены"
            state.textColor = .secondaryLabelColor
        case .cancelled:
            state.stringValue = "Поиск отменён"
            state.textColor = .secondaryLabelColor
        case .limit: state.stringValue = "Превышен лимит поиска"
        case .timeout: state.stringValue = "Истекло время поиска"
        case .invalidAnswer: state.stringValue = "Неверный формат ответа"
        case .invalidSource: state.stringValue = "Неверные ссылки на реплики"
        case .invalidTool: state.stringValue = "Ошибка вызова инструмента"
        case .agent: state.stringValue = "Ошибка запуска Codex"
        case .provider: state.stringValue = "Ошибка ИИ-провайдера"
        case .failed: state.stringValue = "Ошибка поиска"
        }
    }
}
