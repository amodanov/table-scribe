#if canImport(Sparkle)
import AppKit
import Sparkle

final class SparkleUpdateBackend: NSObject, UpdateBackend, SPUUpdaterDelegate, SPUUserDriver {
    private enum Request {
        case information((UpdateCheckResult) -> Void)
        case installation(UpdateRelease, (UpdateInstallEvent) -> Void)

        var events: ((UpdateInstallEvent) -> Void)? {
            if case let .installation(_, events) = self { return events }
            return nil
        }
    }

    private lazy var updater = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                                         userDriver: self, delegate: self)
    private var request: Request?
    private var found: UpdateRelease?
    private var cancelled = false
    private var cancelDownload: (() -> Void)?
    private var expectedLength: UInt64 = 0
    private var receivedLength: UInt64 = 0
    private var reportedPercent = -1

    var canCheck: Bool { request == nil && !updater.sessionInProgress && updater.canCheckForUpdates }

    func start() throws {
        try updater.start()
        updater.automaticallyChecksForUpdates = false
        updater.automaticallyDownloadsUpdates = false
    }

    func check(_ completion: @escaping (UpdateCheckResult) -> Void) {
        request = .information(completion)
        found = nil
        updater.checkForUpdateInformation()
    }

    func install(_ release: UpdateRelease, onEvent: @escaping (UpdateInstallEvent) -> Void) {
        request = .installation(release, onEvent)
        found = nil
        cancelled = false
        updater.checkForUpdates()
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        if !item.isInformationOnlyUpdate { found = release(from: item) }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        guard let request else { return }
        self.request = nil
        cancelDownload = nil
        let nsError = error as NSError?
        let isCurrent = nsError?.domain == SUSparkleErrorDomain && nsError?.code == Int(SUError.noUpdateError.rawValue)
        let didCancel = nsError?.domain == SUSparkleErrorDomain && nsError?.code == Int(SUError.installationCanceledError.rawValue)
        let available = found
        found = nil
        if let nsError, !isCurrent, !didCancel, !cancelled {
            Log.write("update cycle: \(nsError.domain) \(nsError.code)")
        }
        switch request {
        case .information(let completion):
            if let available, error == nil { completion(.available(available)) }
            else { completion(error == nil || isCurrent ? .current : .failed) }
        case let .installation(expected, events):
            if cancelled { events(.ended(.cancelled)) }
            else if let available, available.build != expected.build { events(.ended(.changed(available))) }
            else if didCancel { events(.ended(.cancelled)) }
            else if error != nil && !isCurrent { events(.ended(.failed)) }
            else if available == nil { events(.ended(.current)) }
            else { events(.ended(.finished)) }
        }
    }

    func show(_ request: SPUUpdatePermissionRequest,
                                     reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState,
                         reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard case let .installation(expected, events) = request, !item.isInformationOnlyUpdate else {
            reply(.dismiss)
            return
        }
        let release = release(from: item)
        found = release
        guard release.build == expected.build else {
            reply(.dismiss)
            return
        }
        if state.stage == .installing {
            events(.ready(install: { reply(.install) }, cancel: { [weak self] in
                self?.cancelled = true
                reply(.skip)
            }))
        } else {
            reply(.install)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) { acknowledgement() }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        cancelDownload = cancellation
        expectedLength = 0
        receivedLength = 0
        reportedPercent = -1
        reportDownload()
    }

    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) {
        expectedLength = length
        reportDownload()
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        receivedLength += length
        reportDownload()
    }

    private func reportDownload() {
        let progress = expectedLength > 0 ? min(1, Double(receivedLength) / Double(expectedLength)) : nil
        let percent = progress.map { Int($0 * 100) } ?? -2
        guard percent != reportedPercent else { return }
        reportedPercent = percent
        request?.events?(.downloading(progress: progress, cancel: { [weak self] in
            guard let self, let cancelDownload else { return }
            self.cancelled = true
            self.cancelDownload = nil
            cancelDownload()
        }))
    }

    func showDownloadDidStartExtractingUpdate() {
        cancelDownload = nil
        request?.events?(.preparing)
    }

    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        request?.events?(.ready(install: { reply(.install) }, cancel: { [weak self] in
            self?.cancelled = true
            reply(.skip)
        }))
    }

    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool,
                              retryTerminatingApplication: @escaping () -> Void) {
        request?.events?(.installing)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {}

    private func release(from item: SUAppcastItem) -> UpdateRelease {
        let notes = item.itemDescriptionFormat == "plain-text" ? item.itemDescription ?? "" : ""
        return UpdateRelease(build: item.versionString, version: item.displayVersionString, notes: notes)
    }
}
#endif
