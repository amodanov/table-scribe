import AppKit

/// Пять последовательных кликов определяет AppKit: клики в другом месте
/// или с длинным интервалом автоматически начинают новую последовательность.
final class SampleAccessLabel: NSTextField {
    var onOpen: (() -> Void)?
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 5 { onOpen?() }
    }
}

final class AudioSampleView: NSView {
    var isBusy: Bool { recorder.state != .idle }
    private let recorder: AudioSampleRecorder
    private let microphone: () -> (String, String)
    private let recordButton = NSButton(title: "Запись сэмпла", target: nil, action: nil)
    private let folderButton = NSButton(title: "Папка сэмплов", target: nil, action: nil)
    private let chooseButton = NSButton(title: "Выбрать папку сэмпла…", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let pathLabel = NSTextField(labelWithString: "")
    private let timerLabel = NSTextField(labelWithString: "00:00 / 01:00")
    private let indicator = NSTextField(labelWithString: "●")
    private let waveform = WaveformView(frame: .zero)
    private var selectedDirectory: URL?
    private static let folderKey = "TableScribeAudioSampleDirectory"

    init(recorder: AudioSampleRecorder = AudioSampleRecorder(), initialDirectory: URL? = nil, microphone: @escaping () -> (String, String)) {
        self.recorder = recorder
        self.microphone = microphone
        if let initialDirectory {
            selectedDirectory = initialDirectory
        } else if let stored = UserDefaults.standard.string(forKey: Self.folderKey) {
            selectedDirectory = URL(fileURLWithPath: stored, isDirectory: true)
        } else {
            selectedDirectory = AudioSampleRecorder.sourceProject?.appendingPathComponent("local-audio-samples", isDirectory: true)
        }
        super.init(frame: .zero)
        build()
        recorder.onChange = { [weak self] in self?.refresh() }
        recorder.onSpectrum = { [weak self] levels in self?.waveform.setSpectrum(levels) }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func stopIfRecording() {
        if recorder.state == .recording || recorder.state == .preparing { recorder.stop() }
    }

    private func build() {
        indicator.font = .systemFont(ofSize: 17)
        timerLabel.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
        timerLabel.identifier = NSUserInterfaceItemIdentifier("sample-timer")
        let meter = NSBox()
        meter.boxType = .custom
        meter.borderWidth = 0
        meter.fillColor = NSColor(white: 0.07, alpha: 1)
        meter.cornerRadius = 10
        meter.contentViewMargins = NSSize(width: 12, height: 6)
        meter.contentView = waveform
        meter.widthAnchor.constraint(equalToConstant: 180).isActive = true
        meter.heightAnchor.constraint(equalToConstant: 38).isActive = true
        waveform.setAccessibilityLabel("Уровень записываемого звука")
        let meterRow = NSStackView(views: [indicator, timerLabel, meter])
        meterRow.orientation = .horizontal
        meterRow.alignment = .centerY
        meterRow.spacing = 12
        recordButton.target = self; recordButton.action = #selector(toggleRecording)
        recordButton.identifier = NSUserInterfaceItemIdentifier("record-audio-sample")
        folderButton.target = self; folderButton.action = #selector(openFolder)
        chooseButton.target = self; chooseButton.action = #selector(chooseFolder)
        let buttons = NSStackView(views: [recordButton, chooseButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        pathLabel.font = .systemFont(ofSize: 11)
        pathLabel.textColor = .secondaryLabelColor
        pathLabel.lineBreakMode = .byTruncatingMiddle
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

        let recording = SettingsCard()
        recording.addRow(SettingsContentRow(meterRow, verticalInset: 16))
        recording.addRow(SettingsContentRow(buttons, verticalInset: 10))

        let details = SettingsCard()
        details.addRow(SettingsRow(title: "Папка сэмплов", subtitleView: pathLabel,
                                   trailing: [folderButton], subtitleWidth: 155))
        details.addRow(SettingsRow(title: "Файлы", subtitle: "WAV и JSON с уровнями звука", subtitleWidth: 220))
        details.addRow(SettingsRow(title: "Состояние", subtitleView: status, subtitleWidth: 240))

        let left = SettingsSection(title: "Микрофон", card: recording)
        let right = SettingsSection(title: "Информация о сэмпле", card: details)
        let stack = NSStackView(views: [left, right])
        stack.orientation = .horizontal
        stack.alignment = .top
        stack.distribution = .fillEqually
        stack.spacing = 16
        addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    private func refresh() {
        let active = recorder.state == .recording
        let idle = recorder.state == .idle
        recordButton.title = active ? "Остановить и сохранить" : "Запись сэмпла"
        recordButton.isEnabled = idle || active
        chooseButton.isEnabled = idle
        indicator.textColor = active ? .systemRed : .tertiaryLabelColor
        indicator.setAccessibilityLabel(active ? "Идёт запись" : "Запись остановлена")
        let seconds = recorder.elapsedSeconds
        timerLabel.stringValue = String(format: "%02d:%02d / 01:00", seconds / 60, seconds % 60)
        status.stringValue = recorder.message
        pathLabel.stringValue = selectedDirectory?.path ?? "Папка не выбрана"
        pathLabel.toolTip = selectedDirectory?.path
        if !active { waveform.reset() }
    }

    @objc private func toggleRecording() {
        if recorder.state == .recording { recorder.stop(); return }
        guard recorder.state == .idle else { return }
        if selectedDirectory == nil { selectFolder(startRecording: true); return }
        guard let selectedDirectory else { return }
        let (name, uid) = microphone()
        recorder.start(directory: selectedDirectory, microphone: name, deviceUID: uid)
    }

    @objc private func chooseFolder() { selectFolder(startRecording: false) }

    private func selectFolder(startRecording: Bool) {
        guard recorder.state == .idle, let window else { return }
        let picker = NSOpenPanel()
        picker.title = "Папка для аудиосэмплов"
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.allowsMultipleSelection = false
        picker.directoryURL = selectedDirectory
        picker.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let folder = picker.url else { return }
            do {
                self.selectedDirectory = try AudioSampleRecorder.prepareSampleDirectory(at: folder)
                UserDefaults.standard.set(self.selectedDirectory!.path, forKey: Self.folderKey)
                self.refresh()
                if startRecording { self.toggleRecording() }
            } catch { self.status.stringValue = error.localizedDescription }
        }
    }

    @objc private func openFolder() {
        guard let selectedDirectory else { chooseFolder(); return }
        do { NSWorkspace.shared.open(try AudioSampleRecorder.prepareSampleDirectory(at: selectedDirectory)) }
        catch { status.stringValue = error.localizedDescription }
    }
}
