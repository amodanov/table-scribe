import AppKit
import Combine

struct UpdateRelease: Codable, Equatable {
    let build: String
    let version: String
    let notes: String
}

enum UpdateCheckResult {
    case available(UpdateRelease), current, failed
}

enum UpdateInstallEvent {
    case downloading(progress: Double?, cancel: () -> Void)
    case preparing
    case ready(install: () -> Void, cancel: () -> Void)
    case installing
    case ended(UpdateInstallResult)
}

enum UpdateInstallResult {
    case changed(UpdateRelease), current, cancelled, failed, finished
}

/// All calls and callbacks run on the main thread.
protocol UpdateBackend: AnyObject {
    var canCheck: Bool { get }
    func start() throws
    func check(_ completion: @escaping (UpdateCheckResult) -> Void)
    func install(_ release: UpdateRelease, onEvent: @escaping (UpdateInstallEvent) -> Void)
}

final class UpdateCoordinator: ObservableObject {
    static let shared = UpdateCoordinator()
    static let didChange = Notification.Name("TableScribeUpdateChanged")
    static let automaticInterval: TimeInterval = 4 * 60 * 60

    enum Phase: Equatable {
        case idle, checking, current, available, checkFailed
        case waiting, downloading(Double?), preparing, installing, installFailed
    }

    enum Presentation: Equatable {
        case launcher, menu, settings, changelog
    }

    private enum Key {
        static let automatic = "TableScribeAutomaticUpdates"
        static let lastCheck = "TableScribeLastUpdateAttempt"
        static let release = "TableScribeUpdateRelease"
        static let dismissed = "TableScribeUpdateDismissed"
    }

    let installedVersion: String
    private let installedBuild: String
    private let defaults: UserDefaults
    private var backend: UpdateBackend?
    private var waitingTimer: Timer?
    private var pendingInstall: (() -> Void)?
    private var cancelInstall: (() -> Void)?
    private var dismissed = false
    private var checkingAutomatically = false

    private(set) var phase: Phase = .idle
    private(set) var release: UpdateRelease?
    private(set) var presentation: Presentation?
    private(set) var automaticChecks: Bool
    var isBusy: () -> Bool = { false }

    var isInstalling: Bool { phase == .installing }

    var canCheck: Bool {
        switch phase {
        case .idle, .current, .available, .checkFailed, .installFailed: return true
        case .checking, .waiting, .downloading, .preparing, .installing: return false
        }
    }

    var bannerRelease: UpdateRelease? {
        guard automaticChecks, !dismissed, canCheck else { return nil }
        return release
    }

    var status: String {
        switch phase {
        case .idle: return "Обновления ещё не проверялись"
        case .checking: return "Проверяю обновления…"
        case .current: return "Установлена актуальная версия"
        case .available: return release.map { "Доступна версия \($0.version)" } ?? ""
        case .checkFailed: return "Не удалось проверить обновления"
        case .waiting: return "Обновление отложено"
        case .downloading: return "Скачиваю TableScribe \(release?.version ?? "")"
        case .preparing: return "Подготавливаю обновление…"
        case .installing: return "Устанавливаю обновление…"
        case .installFailed: return "Не удалось установить обновление"
        }
    }

    init(defaults: UserDefaults = .standard, bundle: Bundle = .main,
         version: String? = nil, build: String? = nil) {
        self.defaults = defaults
        installedVersion = version ?? bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        installedBuild = build ?? bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        automaticChecks = defaults.object(forKey: Key.automatic) as? Bool ?? true
        if let data = defaults.data(forKey: Key.release),
           let saved = try? JSONDecoder().decode(UpdateRelease.self, from: data),
           saved.build.compare(installedBuild, options: .numeric) == .orderedDescending {
            release = saved
            dismissed = defaults.bool(forKey: Key.dismissed)
            phase = .available
        }
    }

    func start(backend: UpdateBackend) {
        guard self.backend == nil else { return }
        do {
            try backend.start()
            self.backend = backend
        } catch {
            phase = .checkFailed
            changed()
        }
    }

    func setAutomaticChecks(_ enabled: Bool) {
        automaticChecks = enabled
        defaults.set(enabled, forKey: Key.automatic)
        changed()
    }

    func checkAutomatically(now: Date = Date()) {
        guard automaticChecks, canCheck, let backend, backend.canCheck else { return }
        if let last = defaults.object(forKey: Key.lastCheck) as? Date {
            let elapsed = now.timeIntervalSince(last)
            if elapsed >= 0, elapsed < Self.automaticInterval { return }
        }
        beginCheck(backend, now: now, automatic: true)
    }

    /// The menu presents a result panel. A settings check reports its result inline.
    func checkManually(fromMenu: Bool, now: Date = Date()) {
        guard canCheck || phase == .checking else { return }
        if fromMenu { presentation = .menu }
        if phase == .checking {
            checkingAutomatically = false
            changed()
            return
        }
        guard let backend, backend.canCheck else {
            phase = .checkFailed
            changed()
            return
        }
        beginCheck(backend, now: now, automatic: false)
    }

    private func beginCheck(_ backend: UpdateBackend, now: Date, automatic: Bool) {
        defaults.set(now, forKey: Key.lastCheck)
        checkingAutomatically = automatic
        phase = .checking
        changed()
        backend.check { [weak self] result in self?.finishCheck(result) }
    }

    private func finishCheck(_ result: UpdateCheckResult) {
        let mayOffer = checkingAutomatically ? automaticChecks : true
        checkingAutomatically = false
        switch result {
        case .available(let found):
            store(found)
            if mayOffer { setDismissed(false) }
            phase = .available
        case .current:
            store(nil)
            setDismissed(false)
            phase = .current
        case .failed:
            phase = .checkFailed
        }
        changed()
    }

    func showDetails(_ origin: Presentation) {
        guard release != nil, canCheck else { return }
        phase = .available
        presentation = origin
        changed()
    }

    func showChangelog() {
        guard canCheck || (phase == .checking && presentation == nil) else { return }
        presentation = .changelog
        changed()
    }

    func launcherClosed() {
        guard presentation == .launcher else { return }
        if canCheck {
            presentation = nil
        } else {
            presentation = .menu
        }
        changed()
    }

    func dismissBanner() {
        setDismissed(true)
        changed()
    }

    func closePresentation() {
        guard phase != .installing, phase != .preparing else { return }
        if presentation != .changelog {
            if phase == .available { setDismissed(true) }
            if phase == .waiting || isDownloading {
                let cancel = cancelInstall
                clearWaiting()
                cancelInstall = nil
                phase = release == nil ? .idle : .available
                presentation = nil
                changed()
                cancel?()
                return
            }
        }
        presentation = nil
        changed()
    }

    private var isDownloading: Bool {
        if case .downloading = phase { return true }
        return false
    }

    func install() {
        guard let release, canCheck, presentation != nil else { return }
        guard let backend, backend.canCheck else {
            phase = .installFailed
            changed()
            return
        }
        whenIdle(perform: { [weak self] in
            guard let self else { return }
            self.phase = .preparing
            self.changed()
            backend.install(release) { [weak self] event in self?.handleInstall(event) }
        })
    }

    private func handleInstall(_ event: UpdateInstallEvent) {
        switch event {
        case let .downloading(progress, cancel):
            phase = .downloading(progress)
            cancelInstall = cancel
        case .preparing:
            phase = .preparing
            cancelInstall = nil
        case let .ready(install, cancel):
            whenIdle(perform: { [weak self] in
                self?.phase = .installing
                self?.changed()
                install()
            }, cancel: cancel)
            return
        case .installing:
            phase = .installing
        case .ended(let outcome):
            clearWaiting()
            cancelInstall = nil
            switch outcome {
            case .changed(let found):
                store(found)
                phase = .available
            case .current:
                store(nil)
                phase = .current
            case .cancelled, .finished:
                phase = release == nil ? .idle : .available
                presentation = nil
            case .failed:
                phase = .installFailed
            }
        }
        changed()
    }

    private func whenIdle(perform: @escaping () -> Void, cancel: (() -> Void)? = nil) {
        guard isBusy() else { perform(); return }
        pendingInstall = perform
        cancelInstall = cancel
        phase = .waiting
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in self?.resumeInstallationIfIdle() }
        waitingTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        changed()
    }

    func resumeInstallationIfIdle() {
        guard let pendingInstall, !isBusy() else { return }
        clearWaiting()
        cancelInstall = nil
        pendingInstall()
    }

    private func clearWaiting() {
        waitingTimer?.invalidate()
        waitingTimer = nil
        pendingInstall = nil
    }

    private func store(_ value: UpdateRelease?) {
        release = value
        defaults.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.release)
    }

    private func setDismissed(_ value: Bool) {
        dismissed = value
        defaults.set(value, forKey: Key.dismissed)
    }

    private func changed() {
        objectWillChange.send()
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    deinit { waitingTimer?.invalidate() }
}
