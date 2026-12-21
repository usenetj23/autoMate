import AppKit
import AutoMateActions
import AutoMateCore
import AutoMateUI
import Sparkle

/// Updates through Sparkle: the appcast of the newest GitHub release, an EdDSA signature on the feed and on the archive,
/// and the same Developer ID signature on the new app. Sparkle asks once (on the second launch) whether to check
/// automatically; "Check now" works in every mode. The state for the UI lives in `UpdatesModel.shared`.
@MainActor
final class AppUpdater: NSObject {
    static let shared = AppUpdater()

    private let model = UpdatesModel.shared
    private var controller: SPUStandardUpdaterController?
    private var observations: [NSKeyValueObservation] = []
    private var notifier: (any NotificationPosting)?

    /// Starts Sparkle in the app bundle when Info.plist has an update key; otherwise leaves the model unavailable.
    func start(notifier: (any NotificationPosting)?, log: (String) -> Void) {
        guard controller == nil else { return }
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        guard Bundle.main.bundleURL.pathExtension == "app", UpdateFeed.isConfigured(publicKey: key) else {
            log("aktualizacje: ta kompilacja nie ma klucza aktualizacji, Sparkle nie startuje")
            return
        }
        self.notifier = notifier
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        let updater = controller.updater
        do {
            try updater.start()
        } catch {
            log("aktualizacje: Sparkle nie wystartował: \(error.localizedDescription)")
            return
        }
        model.isAvailable = true
        model.onSetMode = { [weak self] mode in self?.setMode(mode) }
        model.onCheckNow = { [weak self] in self?.checkNow() }
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.model.canCheck = updater.canCheckForUpdates }
            },
            updater.observe(\.automaticallyChecksForUpdates, options: [.initial, .new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.readMode() }
            },
            updater.observe(\.automaticallyDownloadsUpdates, options: [.initial, .new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.readMode() }
            },
        ]
    }

    private func setMode(_ newMode: UpdateMode) {
        guard let updater = controller?.updater else { return }
        updater.automaticallyChecksForUpdates = newMode.checksAutomatically
        updater.automaticallyDownloadsUpdates = newMode.downloadsAutomatically
        readMode()
    }

    /// Sparkle's own window: the check, then the release notes, download and install, all with the person's consent.
    private func checkNow() {
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }

    private func readMode() {
        guard let updater = controller?.updater else { return }
        model.mode = UpdateMode(checks: updater.automaticallyChecksForUpdates, downloads: updater.automaticallyDownloadsUpdates)
    }

    /// A scheduled check found a version while autoMate works in the background: a banner and a menu item instead of
    /// Sparkle's window over whatever the person is doing (Sparkle's "gentle reminders").
    fileprivate func offer(version: String, isDownloaded: Bool) {
        model.pendingVersion = version
        let body = isDownloaded
            ? L("autoMate \(version) jest pobrane i zainstaluje się przy zamknięciu aplikacji.")
            : L("autoMate \(version) jest gotowe do instalacji. Szczegóły w menu autoMate na pasku.")
        guard let notifier else { return }
        Task { try? await notifier.post(title: L("Dostępna nowa wersja"), body: body) }
    }
}

extension AppUpdater: SPUUpdaterDelegate {
    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        FileHandle.standardError.write(Data("aktualizacje: \(error.localizedDescription)\n".utf8))
    }
}

extension AppUpdater: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(
        _ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool
    ) -> Bool {
        immediateFocus
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState
    ) {
        guard !handleShowingUpdate else { return }
        let version = update.displayVersionString
        // In automatic mode Sparkle may have downloaded it already: then the banner says so.
        let isDownloaded = state.stage != .notDownloaded
        MainActor.assumeIsolated { offer(version: version, isDownloaded: isDownloaded) }
    }

    nonisolated func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) {
        MainActor.assumeIsolated { model.pendingVersion = nil }
    }
}
