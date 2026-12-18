import Foundation

private final class FakeBackend: UpdateBackend {
    var canCheck: Bool { pendingCheck == nil && pendingInstall == nil }
    var checks = 0
    var installAttempts = 0
    var pendingCheck: ((UpdateCheckResult) -> Void)?
    var pendingInstall: ((UpdateInstallEvent) -> Void)?

    func start() throws {}

    func check(_ completion: @escaping (UpdateCheckResult) -> Void) {
        precondition(canCheck)
        checks += 1
        pendingCheck = completion
    }

    func finish(_ result: UpdateCheckResult) {
        let completion = pendingCheck
        pendingCheck = nil
        completion?(result)
    }

    func install(_ release: UpdateRelease, onEvent: @escaping (UpdateInstallEvent) -> Void) {
        precondition(canCheck)
        installAttempts += 1
        pendingInstall = onEvent
    }

    func finishInstall(_ result: UpdateInstallResult) {
        let events = pendingInstall
        pendingInstall = nil
        events?(.ended(result))
    }
}

private let suite = "TableScribeUpdatesTests.\(UUID().uuidString)"
private let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }

private let release = UpdateRelease(build: "20", version: "1.0", notes: "Обновление и список изменений")
private let now = Date(timeIntervalSince1970: 100_000)
private let fourHours = UpdateCoordinator.automaticInterval
private let updates = UpdateCoordinator(defaults: defaults, version: "2.0", build: "19")
private let backend = FakeBackend()

updates.start(backend: backend)
updates.checkAutomatically(now: now)
updates.checkAutomatically(now: now)
precondition(backend.checks == 1, "Launch and launcher share one network check.")
backend.finish(.available(release))
precondition(updates.bannerRelease == release)
updates.dismissBanner()
precondition(updates.bannerRelease == nil)

private let reopened = UpdateCoordinator(defaults: defaults, version: "2.0", build: "19")
private let reopenedBackend = FakeBackend()
reopened.start(backend: reopenedBackend)
reopened.checkAutomatically(now: now.addingTimeInterval(fourHours - 1))
precondition(reopenedBackend.checks == 0 && reopened.release == release && reopened.bannerRelease == nil,
             "A higher build stays available even when the displayed version is lower.")
reopened.checkAutomatically(now: now.addingTimeInterval(fourHours))
precondition(reopenedBackend.checks == 1)
reopenedBackend.finish(.available(release))
precondition(reopened.bannerRelease == release)

reopened.setAutomaticChecks(false)
reopened.checkAutomatically(now: now.addingTimeInterval(fourHours * 2))
precondition(reopenedBackend.checks == 1 && reopened.bannerRelease == nil)
reopened.checkManually(fromMenu: true, now: now.addingTimeInterval(fourHours + 1))
precondition(reopenedBackend.checks == 2 && reopened.presentation == .menu)
reopenedBackend.finish(.failed)
precondition(reopened.phase == .checkFailed && reopened.release == release, "An outage preserves the last verified release.")
reopened.closePresentation()
reopened.checkManually(fromMenu: false, now: now.addingTimeInterval(fourHours + 2))
precondition(reopenedBackend.checks == 3 && reopened.presentation == nil)
reopenedBackend.finish(.available(release))
reopened.setAutomaticChecks(true)
reopened.checkAutomatically(now: now.addingTimeInterval(fourHours * 2 + 1))
precondition(reopenedBackend.checks == 3, "The manual attempt restarts the automatic interval.")

private var busy = true
reopened.isBusy = { busy }
reopened.showDetails(.launcher)
reopened.install()
precondition(reopened.phase == .waiting && reopenedBackend.installAttempts == 0)
reopened.closePresentation()
busy = false
reopened.resumeInstallationIfIdle()
precondition(reopenedBackend.installAttempts == 0, "Cancellation must clear queued installation.")

reopened.showDetails(.launcher)
reopened.install()
precondition(reopenedBackend.installAttempts == 1)
busy = true
private var committed = false
reopenedBackend.pendingInstall?(.ready(install: { committed = true }, cancel: {}))
precondition(reopened.phase == .waiting && !committed, "Re-check the busy state after the download.")
busy = false
reopened.resumeInstallationIfIdle()
precondition(reopened.isInstalling && committed)
reopenedBackend.finishInstall(.failed)
precondition(reopened.phase == .installFailed && !reopened.isInstalling)
reopened.closePresentation()
reopened.checkManually(fromMenu: true)
reopened.closePresentation()
reopenedBackend.finish(.current)
precondition(reopened.phase == .current && reopened.release == nil && reopened.presentation == nil)

print("updates: automatic interval across launches, manual checks, cached release, installation deferral and cancellation passed")
