import AppKit

/// Каждая полоса показывает свою частоту в текущем кадре, без сдвига влево.
struct WaveformLevels {
    static let count = AudioSpectrumAnalyzer.bandCount
    private(set) var levels = [CGFloat](repeating: 0, count: count)

    mutating func update(_ values: [CGFloat]) {
        for index in 0..<Self.count {
            let value = index < values.count ? values[index] : 0
            levels[index] = value.isFinite ? min(1, max(0, value)) : 0
        }
    }

    mutating func reset() { levels = [CGFloat](repeating: 0, count: Self.count) }
}

final class WaveformView: NSView {
    private var current = WaveformLevels()
    var tint = NSColor(white: 1, alpha: 0.88) {
        didSet { if oldValue != tint { needsDisplay = true } }
    }
    var showsAura = false
    var showsSilenceLine = false
    private var aura = RecordingAuraEnvelope()
    private var auraTimer: Timer?
    private var lastFrame: TimeInterval = 0
    /// Цель для ауры вычисляется по тому же кадру, но сглаживается только кнопкой.
    var activityLevel: CGFloat { RecordingAuraEnvelope.target(for: current.levels) }

    func setSpectrum(_ levels: [CGFloat]) {
        guard levels != current.levels else { return }
        current.update(levels)
        if showsAura { animateAura() }
        needsDisplay = true
    }

    func reset() {
        current.reset()
        needsDisplay = true
    }

    private func animateAura() {
        guard auraTimer == nil else { return }
        lastFrame = ProcessInfo.processInfo.systemUptime
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self, self.window != nil else {
                timer.invalidate()
                self?.auraTimer = nil
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            self.aura.advance(toward: self.activityLevel, elapsed: now - self.lastFrame)
            self.lastFrame = now
            self.needsDisplay = true
            if abs(self.aura.level - self.activityLevel) < 0.001 {
                timer.invalidate()
                self.auraTimer = nil
            }
        }
        auraTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    override func draw(_ dirtyRect: NSRect) {
        if showsAura, aura.level > 0 {
            let width = bounds.width * (0.53 + 0.47 * aura.level)
            let height = bounds.height * (0.43 + 0.57 * aura.level)
            tint.withAlphaComponent(0.20 * aura.level).setFill()
            NSBezierPath(roundedRect: NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                             width: width, height: height),
                         xRadius: height / 2, yRadius: height / 2).fill()
        }
        tint.setFill()
        if showsSilenceLine, !current.levels.contains(where: { $0 > 0 }) {
            let rect = NSRect(x: bounds.minX, y: bounds.midY - 0.5, width: bounds.width, height: 1)
            NSBezierPath(roundedRect: rect, xRadius: 0.5, yRadius: 0.5).fill()
            return
        }
        let step = bounds.width / CGFloat(WaveformLevels.count)
        let barWidth = min(2, max(1, step - 1.5))
        for (index, level) in current.levels.enumerated() {
            // Более заметный отклик спокойной речи; аудио для модели не усиливается.
            let height = 1 + sqrt(level) * max(0, bounds.height - 1)
            let rect = NSRect(x: CGFloat(index) * step + (step - barWidth) / 2,
                              y: (bounds.height - height) / 2, width: barWidth, height: height)
            NSBezierPath(roundedRect: rect, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
        }
    }
}
