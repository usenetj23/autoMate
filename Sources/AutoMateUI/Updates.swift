import Foundation
import Observation

/// How autoMate keeps itself up to date. Sparkle stores the two switches behind it
/// (`automaticallyChecksForUpdates`, `automaticallyDownloadsUpdates`); this is the one choice shown in Settings.
public enum UpdateMode: String, CaseIterable, Sendable {
    /// Nothing is checked unless the person clicks "Check now".
    case off
    /// A daily check; a new version is offered, never installed without a click.
    case notify
    /// A daily check; a new version is downloaded, verified and installed when autoMate quits.
    case install

    public init(checks: Bool, downloads: Bool) {
        switch (checks, downloads) {
        case (false, _): self = .off
        case (true, false): self = .notify
        case (true, true): self = .install
        }
    }

    public var checksAutomatically: Bool { self != .off }
    public var downloadsAutomatically: Bool { self == .install }
}

/// Where updates come from and whether this build can verify them.
public enum UpdateFeed {
    /// The appcast attached to the newest published (not draft, not pre-release) release of the public repository.
    public static let url = URL(string: "https://github.com/usenetj23/autoMate/releases/latest/download/appcast.xml")!

    private static let ed25519KeyLength = 32

    /// True when Info.plist carries a real EdDSA public key. Without one Sparkle refuses every update, so the app
    /// does not start it at all (a development build, a fork).
    public static func isConfigured(publicKey: String?) -> Bool {
        guard let text = publicKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              let key = Data(base64Encoded: text) else { return false }
        return key.count == ed25519KeyLength
    }
}

/// What Settings and the menu bar panel show about updates. The `automate` target fills it from Sparkle
/// (`AppUpdater`); this module does not link Sparkle, so its views and tests stay independent of it.
@MainActor @Observable
public final class UpdatesModel {
    public static let shared = UpdatesModel()

    /// False in a build without an update key (development, forks) or outside the app bundle.
    public var isAvailable = false
    /// Sparkle is idle and may start a check (false while a check or an installation is running).
    public var canCheck = false
    public var mode: UpdateMode = .off
    /// A version found by a scheduled check and not yet shown in Sparkle's window (the menu offers it).
    public var pendingVersion: String?

    /// Set by `AppUpdater`; without them the controls do nothing.
    public var onSetMode: ((UpdateMode) -> Void)?
    public var onCheckNow: (() -> Void)?

    public init() {}

    public func setMode(_ newMode: UpdateMode) {
        onSetMode?(newMode)
    }

    public func checkNow() {
        pendingVersion = nil
        onCheckNow?()
    }
}
