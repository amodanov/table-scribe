import AppKit
import SwiftUI

struct DiscordSessionView<SidePanel: View>: View {
    @ObservedObject var recording: DiscordRecording
    let retry: () -> Void
    let chroniclerOpen: Bool
    let replacesParticipants: Bool
    let openChronicler: () -> Void
    let analysisStatus: SessionAnalysis.Status?
    let analysisOptions: MarkdownArchive.Options
    let analysisProviderConfigured: Bool
    let analysisLoading: Bool
    let startAnalysis: () -> Void
    let openAnalysisSettings: () -> Void
    let openArchiveSettings: () -> Void
    let openChronicle: () -> Void
    @ViewBuilder let sidePanel: () -> SidePanel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var search = ""
    @State private var newCharacter = ""
    @State private var characterTarget: DiscordRecording.Participant?
    @State private var showingCharacterEditor = false

    private var roster: [DiscordRecording.Participant] {
        recording.participants.values.filter { $0.present }.sorted {
            if $0.id == recording.gmID { return $1.id != recording.gmID }
            if $1.id == recording.gmID { return false }
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    private var filteredRoster: [DiscordRecording.Participant] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return roster }
        return roster.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || recording.speakerName($0.id)?.localizedCaseInsensitiveContains(query) == true
        }
    }

    private var activeColor: Color {
        colorScheme == .dark ? Color(red: 0.41, green: 0.85, blue: 0.65)
            : Color(red: 0.03, green: 0.46, blue: 0.34)
    }

    private var inCall: Bool {
        switch recording.state {
        case .recording, .reconnecting: return true
        default: return false
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            VStack(spacing: 0) {
                header(now: now)
                Divider()
                if inCall {
                    if case .reconnecting(let message) = recording.state {
                        Label(message, systemImage: "wifi.exclamationmark")
                            .font(.callout)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity)
                            .padding(8)
                        Divider()
                    }
                    HStack(spacing: 0) {
                        transcript(now: now)
                        Divider()
                        ZStack {
                            if replacesParticipants {
                                sidePanel()
                            } else {
                                participants(now: now)
                            }
                        }
                        .frame(width: 332)
                    }
                } else {
                    HStack(spacing: 0) {
                        statusPanel
                        if replacesParticipants {
                            Divider()
                            sidePanel().frame(width: 332)
                        }
                    }
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea(edges: .top)
        .onReceive(NotificationCenter.default.publisher(for: CharacterStore.didChange)) { _ in
            recording.refreshCharacters()
        }
        .alert("Новый персонаж", isPresented: $showingCharacterEditor, presenting: characterTarget) { participant in
            TextField("Имя персонажа", text: $newCharacter)
            Button("Создать") { recording.createCharacter(newCharacter, for: participant.id) }
            Button("Отменить", role: .cancel) {}
        } message: { participant in
            Text("Персонаж будет назначен участнику «\(participant.name)».")
        }
        .alert("Не удалось сохранить персонажа", isPresented: Binding(
            get: { recording.assignmentError != nil },
            set: { if !$0 { recording.assignmentError = nil } }
        )) {
            Button("Закрыть", role: .cancel) {}
        } message: {
            Text(recording.assignmentError ?? "")
        }
    }

    private func header(now: TimeInterval) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(recording.companyName)
                    .font(.custom("Cochin-Italic", size: 30))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                    .help(recording.companyName)
                if !recording.channelName.isEmpty {
                    Label(recording.channelName, systemImage: "headphones")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(recording.channelName)
                }
            }
            Spacer(minLength: 4)
            if inCall {
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Circle().fill(recording.paused ? Color.orange : Color.red).frame(width: 8, height: 8)
                        Text(time(recording.elapsed(at: now))).font(.headline.monospacedDigit())
                    }
                    Text(recording.paused ? "На паузе" : "Идёт запись")
                        .font(.caption).foregroundStyle(.secondary)
                }
                chroniclerButton
                Button(action: recording.togglePause) {
                    Label(recording.paused ? "Продолжить" : "Пауза", systemImage: recording.paused ? "play.fill" : "pause.fill")
                        .frame(minWidth: 92)
                }
                .controlSize(.large)
                .disabled(recording.pausePending)
                Button(action: recording.stop) {
                    Label("Завершить сессию", systemImage: "stop.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.63, green: 0.21, blue: 0.25))
                .controlSize(.large)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 36)
        .padding(.bottom, 20)
    }

    private var chroniclerButton: some View {
        Button(action: openChronicler) {
            Label("Летописец", systemImage: "book")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(chroniclerOpen ? activeColor : Color.primary)
                .padding(.horizontal, 12)
                .frame(height: 29)
                .background(activeColor.opacity(chroniclerOpen ? 0.13 : 0.06), in: Capsule())
                .overlay { Capsule().strokeBorder(activeColor.opacity(chroniclerOpen ? 0.85 : 0.20)) }
        }
        .buttonStyle(.plain)
        .help("Летописец")
    }

    private func transcript(now: TimeInterval) -> some View {
        let spoken = recording.turns.filter { !$0.text.isEmpty }
        let activeParticipants = roster.filter { recording.isSpeaking($0, at: now) }
        let speakers = activeParticipants.map(\.name)
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Расшифровка").font(.title3.bold())
                Spacer()
                Label(recording.paused ? "Пауза" : "В реальном времени", systemImage: "waveform")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(recording.paused ? Color.secondary : activeColor)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)

            if spoken.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "waveform").font(.title2).foregroundStyle(.secondary)
                    Text(recording.paused ? "Распознавание на паузе" : "Ожидаем первые реплики")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 17) {
                        ForEach(spoken, id: \.id) { turn in
                            let participant = recording.participants[turn.track]
                            let name = recording.speakerName(turn.track) ?? "Дорожка \(turn.number)"
                            HStack(alignment: .top, spacing: 12) {
                                avatar(participant?.name ?? name, id: turn.track)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(name).font(.callout.weight(.semibold))
                                            .foregroundStyle(speakerColor(turn.track))
                                            .lineLimit(1).help(name)
                                        Spacer()
                                        Text(time(turn.start)).font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                    }
                                    let separator = turn.stable.isEmpty || turn.draft.isEmpty ? "" : " "
                                    (Text(turn.stable) + Text(separator + turn.draft).foregroundColor(.secondary))
                                        .font(.system(size: 13))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 14)
                }
                .defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(.bottom, for: .sizeChanges)
            }
            Divider().padding(.horizontal, 22)
            HStack(spacing: 8) {
                if let message = recording.liveMessage {
                    Text(message).foregroundStyle(.orange).lineLimit(2)
                } else if recording.paused {
                    Text("Распознавание приостановлено").foregroundStyle(.secondary)
                } else if !speakers.isEmpty {
                    if let first = activeParticipants.max(by: {
                        RecordingAuraEnvelope.target(for: $0.spectrum) < RecordingAuraEnvelope.target(for: $1.spectrum)
                    }) {
                        speakingIcon(spectrum(for: first, at: now)).accessibilityHidden(true)
                    }
                    Text((speakers.count == 1 ? "Говорит " : "Говорят ") + speakers.joined(separator: ", "))
                        .foregroundStyle(activeColor).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("Whisper · " + (["ru": "Русский", "en": "English"][recording.language] ?? "Авто"))
                    .foregroundStyle(.secondary).fixedSize()
            }
            .font(.caption).padding(.horizontal, 22).frame(minHeight: 41)
        }
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private func participants(now: TimeInterval) -> some View {
        VStack(spacing: 12) {
            HStack {
                Text("Участники").font(.title3.bold())
                Spacer()
                Text("Запись: \(roster.filter(\.included).count) из \(roster.count)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Поиск по участнику или персонажу", text: $search)
                    .textFieldStyle(.plain)
            }
            .font(.system(size: 12))
            .padding(6)
            .background(.background, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.quaternary))
            HStack {
                Text("Гейммастер").font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 12)
                Picker("Гейммастер", selection: Binding(
                    get: { recording.gmID }, set: recording.setGM
                )) {
                    Text("Не выбран").tag(nil as String?)
                    ForEach(roster) { participant in Text(participant.name).tag(Optional(participant.id)) }
                    if let id = recording.gmID, let participant = recording.participants[id], !participant.present {
                        Text(participant.name + " · вышел").tag(Optional(id))
                    }
                }
                .labelsHidden()
                .frame(width: 191)
            }
            if filteredRoster.isEmpty {
                Spacer()
                Text(roster.isEmpty ? "В канале пока никого нет" : "Совпадений нет")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(filteredRoster) { participant in
                            Divider()
                            participantRow(participant, now: now)
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func participantRow(_ participant: DiscordRecording.Participant, now: TimeInterval) -> some View {
        let speaking = recording.isSpeaking(participant, at: now)
        return HStack(alignment: .center, spacing: 10) {
            avatar(participant.name, id: participant.id, speaking: speaking)
            VStack(alignment: .leading, spacing: 3) {
                Text(participant.name).font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                    .help(participant.name)
                if participant.id == recording.gmID {
                    HStack(spacing: 5) {
                        Text("Гейммастер")
                        Image(systemName: "crown.fill").accessibilityHidden(true)
                    }
                    .font(.caption.weight(.medium)).foregroundStyle(speakerColor(participant.id))
                } else {
                    characterMenu(participant)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            participantAudioIndicator(participant, speaking: speaking, now: now)
            Toggle("Запись · \(participant.name)", isOn: Binding(
                get: { recording.participants[participant.id]?.included ?? false },
                set: { recording.include(participant.id, $0) }
            ))
            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
            .help("Включить участника в запись. Уже записанные реплики сохраняются.")
        }
        .foregroundStyle(participant.included ? Color.primary : Color.secondary)
        .frame(height: 60)
    }

    private func participantAudioIndicator(_ participant: DiscordRecording.Participant,
                                           speaking: Bool, now: TimeInterval) -> some View {
        ZStack {
            if participant.muted {
                Image(systemName: "mic.slash").foregroundStyle(.secondary)
                    .accessibilityLabel("Микрофон выключен")
            } else if case .recording = recording.state, participant.included, !recording.paused {
                speakingIcon(speaking ? spectrum(for: participant, at: now) : [], showsSilenceLine: true)
                    .accessibilityLabel(speaking ? "Говорит" : "Микрофон включён, тишина")
            }
        }
        .frame(width: 38, height: 15, alignment: .center)
    }

    private func characterMenu(_ participant: DiscordRecording.Participant) -> some View {
        let selected = recording.characterID(participant.id)
        let character = recording.characters.first { $0.id == selected }
        let title = character?.name ?? "Назначить персонажа"
        return HStack(spacing: 5) {
            Text(title).lineLimit(1).accessibilityHidden(true)
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).accessibilityHidden(true)
        }
        .font(.caption)
        .foregroundStyle(character == nil ? Color.accentColor : Color.secondary)
        .overlay {
            characterChoices(participant, selected: selected, title: title)
        }
    }

    private func characterChoices(_ participant: DiscordRecording.Participant, selected: UUID?, title: String) -> some View {
        Menu {
            Button {
                recording.assignCharacter(nil, to: participant.id)
            } label: {
                if selected == nil { Label("Без персонажа", systemImage: "checkmark") }
                else { Text("Без персонажа") }
            }
            ForEach(recording.characters) { option in
                Button {
                    recording.assignCharacter(option.id, to: participant.id)
                } label: {
                    if option.id == selected { Label(option.name, systemImage: "checkmark") }
                    else { Text(option.name) }
                }
            }
            Divider()
            Button("Создать персонажа…", systemImage: "plus") {
                characterTarget = participant
                newCharacter = ""
                showingCharacterEditor = true
            }
        } label: {
            Color.clear.contentShape(Rectangle()).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .help(title)
    }

    private func spectrum(for participant: DiscordRecording.Participant, at now: TimeInterval) -> [CGFloat] {
        guard let last = participant.lastAudio, now - last < 0.18 else { return [] }
        return participant.spectrum
    }

    @ViewBuilder
    private func speakingIcon(_ spectrum: [CGFloat], showsSilenceLine: Bool = false) -> some View {
        if reduceMotion {
            if showsSilenceLine && !spectrum.contains(where: { $0.isFinite && $0 > 0 }) {
                Capsule().fill(activeColor).frame(width: 38, height: 1)
            } else {
                Image(systemName: "waveform").foregroundStyle(activeColor)
            }
        } else {
            DiscordSpeakingWave(spectrum: spectrum, color: NSColor(activeColor), showsSilenceLine: showsSilenceLine)
                .frame(width: 38, height: 15)
        }
    }

    private func avatar(_ name: String, id: String, speaking: Bool = false) -> some View {
        let color = speakerColor(id)
        let initials = name.split(separator: " ").prefix(2).compactMap(\.first)
        return Text(String(initials).uppercased())
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 29, height: 29)
            .background(color.opacity(0.13), in: Circle())
            .overlay(Circle().strokeBorder(speaking ? activeColor : Color.clear))
            .accessibilityHidden(true)
    }

    private func speakerColor(_ id: String) -> Color {
        let dark = colorScheme == .dark
        let palette = dark ? [0x68d8a6, 0x85bbff, 0xd4a5f4, 0xf3a4b7, 0xa2d48a, 0xa8adf1]
            : [0x087557, 0x1e66ae, 0x824197, 0xa84260, 0x39712c, 0x5050a1]
        let index = id.utf8.reduce(0) { ($0 * 31 + Int($1)) % palette.count }
        let hex = id == recording.gmID ? (dark ? 0xf1c77d : 0x8e5c12) : palette[index]
        return Color(red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }

    private var statusPanel: some View {
        VStack(spacing: 14) {
            switch recording.state {
            case .idle, .recording, .reconnecting:
                EmptyView()
            case .connecting:
                ProgressView()
                Text("Подключаемся к каналу").font(.title2.bold())
                Button("Отменить", action: recording.stop)
            case .stopping:
                ProgressView()
                Text("Сохраняем дорожки Discord…").font(.title2.bold())
            case .processing(let message):
                ProgressView()
                Text("Распознаём речь").font(.title2.bold())
                Text(message).foregroundStyle(.secondary)
            case .ready(let file, let message):
                readyPanel(file: file, message: message)
            case .failed(let message, let directory):
                Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(.orange)
                Text(recording.channelName.isEmpty ? "Бот не смог войти в канал" : "Расшифровка не готова")
                    .font(.title2.bold())
                Text(message).foregroundStyle(.secondary)
                if let directory {
                    Button("Открыть дорожки") { NSWorkspace.shared.open(directory) }
                } else {
                    Button("Повторить", action: retry).buttonStyle(.borderedProminent)
                }
                Button("На главный экран", action: recording.returnToLauncher).buttonStyle(.link)
            }
        }
        .multilineTextAlignment(.center)
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func readyPanel(file: URL, message: String) -> some View {
        let status = analysisStatus ?? .init(sourceAvailable: false)
        let options = status.activeOptions ?? analysisOptions
        let done = options.usesAI && status.sourceAvailable && !status.needsWork(options)
        let interrupted = options.usesAI && status.attempted && status.needsWork(options) && !status.running
        let canStart = status.sourceAvailable && options.usesAI && !status.running
            && (analysisProviderConfigured || status.needsPublication && !status.needsSummary(options) && !status.needsSpeech(options))
        Image(systemName: status.running ? "waveform.circle" : interrupted ? "exclamationmark.triangle" : "checkmark.circle")
            .font(.system(size: 33)).foregroundStyle(interrupted ? .orange : activeColor)
        Text(status.running ? "Идёт анализ сессии" : done ? "Анализ завершён" : interrupted ? "Анализ не завершён" : "Расшифровка готова")
            .font(.title2.bold())
        if message != "Расшифровка готова." { Text(message).foregroundStyle(.secondary) }
        if status.running || interrupted {
            SessionAnalysisStages(status: status, options: options).frame(width: 304).padding(.vertical, 8)
            Text(status.running ? "Анализ продолжится в фоне.\nЗа прогрессом можно следить в «Хронике»." : status.message(options))
                .foregroundStyle(.secondary)
        } else if done {
            Text("Результаты анализа сохранены в «Хронике».").foregroundStyle(.secondary)
        } else if options.usesAI {
            if analysisLoading && !status.sourceAvailable {
                ProgressView().controlSize(.small)
                Text("Сохраняем расшифровку в архив…").foregroundStyle(.secondary)
            } else if !status.sourceAvailable {
                Text("Для анализа требуется сохранённая расшифровка в архиве Markdown.").foregroundStyle(.secondary)
            } else if !analysisProviderConfigured {
                Text("Чтобы запустить анализ, выберите профиль ИИ в настройках.").foregroundStyle(.secondary)
            } else {
                Text(options.includeSummary && options.classifySpeech ? "ИИ подготовит саммари и разметит реплики персонажей."
                     : options.includeSummary ? "ИИ подготовит саммари сессии." : "ИИ разметит реплики персонажей.")
                    .foregroundStyle(.secondary)
            }
        }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                analysisActions(status: status, options: options, done: done, canStart: canStart, file: file)
            }.fixedSize(horizontal: true, vertical: false)
            VStack(spacing: 8) {
                analysisActions(status: status, options: options, done: done, canStart: canStart, file: file)
            }
        }
        .padding(.top, 8)
        if !status.running {
            Button("На главный экран", action: recording.returnToLauncher).buttonStyle(.link).foregroundStyle(activeColor)
        }
    }

    @ViewBuilder private func analysisActions(status: SessionAnalysis.Status, options: MarkdownArchive.Options,
                                               done: Bool, canStart: Bool, file: URL) -> some View {
        if status.running {
            Button("На главный экран", action: recording.returnToLauncher)
                .buttonStyle(SessionAnalysisButtonStyle(height: 34))
        } else if done {
            Button(action: openChronicle) { Label("Открыть хронику", systemImage: "book") }
                .buttonStyle(SessionAnalysisButtonStyle(height: 34))
        } else if canStart {
            Button(action: startAnalysis) {
                Label(status.action(options), systemImage: status.attempted ? "arrow.clockwise" : "sparkles")
            }
            .buttonStyle(SessionAnalysisButtonStyle(height: 34))
        } else if options.usesAI && !analysisLoading {
            Button(action: status.sourceAvailable ? openAnalysisSettings : openArchiveSettings) {
                Label(status.sourceAvailable ? "Настройки анализа" : "Настройки архива", systemImage: "gearshape")
            }
            .buttonStyle(SessionAnalysisButtonStyle(height: 34))
        }
        Button("Открыть расшифровку") { NSWorkspace.shared.open(file) }
            .buttonStyle(SessionAnalysisButtonStyle(prominent: false, height: 34))
    }

    private func time(_ seconds: TimeInterval) -> String {
        let value = Int(seconds)
        return String(format: "%02d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
    }
}


private struct DiscordSpeakingWave: NSViewRepresentable {
    let spectrum: [CGFloat]
    let color: NSColor
    let showsSilenceLine: Bool

    func makeNSView(context: Context) -> WaveformView {
        let view = WaveformView()
        view.showsAura = true
        view.showsSilenceLine = showsSilenceLine
        return view
    }

    func updateNSView(_ view: WaveformView, context: Context) {
        view.tint = color
        view.setSpectrum(spectrum.isEmpty ? Array(repeating: 0, count: WaveformLevels.count) : spectrum)
    }
}
