import AutoMateCore
import AppKit
import ApplicationServices
import AutoMateSources
@preconcurrency import CoreBluetooth
import EventKit
import Foundation
import Intents
import UserNotifications

/// Błąd `tccutil` z jego komunikatem.
struct TCCResetError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Produkcyjny katalog zgód. Odczyt statusów nie wywołuje monitów; monit pokazuje tylko `request`.
/// Bez testów jednostkowych (kod systemowy); logika listy i resetu jest w `PermissionsModel`.
public final class LivePermissionCatalog: PermissionCatalog, @unchecked Sendable {
    private let lock = NSLock()
    /// Menedżer Bluetooth musi żyć do odpowiedzi użytkownika na monit.
    private var bluetoothManager: CBCentralManager?
    private var eventStore: EKEventStore?

    public init() {}

    public var bundleIdentifier: String? {
        Bundle.main.bundlePath.hasSuffix(".app") ? Bundle.main.bundleIdentifier : nil
    }

    public func status(_ permission: AppPermission) async -> PermissionStatus {
        switch permission {
        case .calendars, .reminders:
            switch EKEventStore.authorizationStatus(for: permission == .calendars ? .event : .reminder) {
            case .fullAccess: .granted
            case .notDetermined: .notDetermined
            case .restricted: .restricted
            default: .denied                                  // także „tylko zapis”: do odczytu wydarzeń to za mało
            }
        case .location:
            switch LocationService.shared.authorization {
            case .granted: .granted
            case .denied: .denied
            case .undetermined: .notDetermined
            }
        case .bluetooth:
            switch CBManager.authorization {
            case .allowedAlways: .granted
            case .notDetermined: .notDetermined
            case .restricted: .restricted
            default: .denied
            }
        case .accessibility:
            AXIsProcessTrusted() ? .granted : .denied         // system nie odróżnia „nie pytano” od odmowy
        case .focus:
            switch INFocusStatusCenter.default.authorizationStatus {
            case .authorized: .granted
            case .notDetermined: .notDetermined
            case .restricted: .restricted
            default: .denied
            }
        case .notifications:
            if bundleIdentifier == nil {
                .unknown
            } else {
                switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
                case .authorized, .provisional, .ephemeral: .granted
                case .notDetermined: .notDetermined
                default: .denied
                }
            }
        case .fullDiskAccess:
            Self.hasFullDiskAccess() ? .granted : .denied
        case .automation, .automationFinder, .automationTV, .automationMusic:
            Self.automationStatus(target: permission.automationTarget ?? Self.automationTarget)
        }
    }

    // MARK: - Automatyzacja (Apple Events)

    /// Reprezentatywny cel: skrypty z reguł najczęściej sterują System Events. System dodaje aplikację do listy
    /// Automatyzacji dopiero po tym, jak **sama** wyśle zdarzenie do danego celu, więc bez `request` lista jest pusta.
    static let automationTarget = "com.apple.systemevents"

    private static func determineAutomation(target: String, ask: Bool) -> OSStatus {
        var address = AEAddressDesc()
        let bytes = Array(target.utf8)
        guard AECreateDesc(DescType(typeApplicationBundleID), bytes, bytes.count, &address) == noErr else { return OSStatus(paramErr) }
        defer { AEDisposeDesc(&address) }
        return AEDeterminePermissionToAutomateTarget(&address, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
    }

    private static func isTargetRunning(_ target: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: target).isEmpty
    }

    /// Odczyt bez monitu. Cel musi działać, żeby system w ogóle odpowiedział; gdy nie działa, nie wiemy, więc traktujemy to
    /// jak „jeszcze nie pytano” (przycisk „Zezwól…” uruchamia cel i pyta).
    static func automationStatus(target: String = automationTarget) -> PermissionStatus {
        guard isTargetRunning(target) else { return .notDetermined }
        switch determineAutomation(target: target, ask: false) {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(errAEEventWouldRequireUserConsent): return .notDetermined
        default: return .unknown
        }
    }

    private static func requestAutomation(target: String) async {
        if !isTargetRunning(target), let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            configuration.addsToRecentItems = false
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            try? await Task.sleep(for: .milliseconds(800))            // cel musi zdążyć zarejestrować się w systemie
        }
        // Blokuje do odpowiedzi użytkownika na monit, więc poza wątkiem głównym i poza pulą kooperacyjną.
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                _ = Self.determineAutomation(target: target, ask: true)
                continuation.resume()
            }
        }
    }

    /// System nie ma API do odczytu tej zgody. Sprawdzianem jest listowanie katalogów, które macOS chroni Pełnym dostępem do dysku
    /// (bez monitu, bez zmian na dysku). Plik `TCC.db` się do tego nie nadaje: na nowszych systemach użytkownika w ogóle nie ma.
    /// Pierwszy istniejący katalog rozstrzyga; gdy żadnego nie ma, nie da się stwierdzić zgody (false).
    static let fullDiskAccessProbes = ["/Library/Safari", "/Library/Mail", "/Library/Messages", "/Library/Application Support/AddressBook"]

    static func hasFullDiskAccess(home: String = NSHomeDirectory(), fileManager: FileManager = .default) -> Bool {
        for relative in fullDiskAccessProbes {
            let path = home + relative
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            return (try? fileManager.contentsOfDirectory(atPath: path)) != nil
        }
        return false
    }

    public func request(_ permission: AppPermission) async {
        switch permission {
        case .calendars:
            let store = EKEventStore()
            lock.withLock { eventStore = store }
            _ = try? await store.requestFullAccessToEvents()
        case .reminders:
            let store = EKEventStore()
            lock.withLock { eventStore = store }
            _ = try? await store.requestFullAccessToReminders()
        case .location:
            LocationService.shared.ensureStarted()
            await settle()
        case .bluetooth:
            // Samo utworzenie menedżera pokazuje monit.
            await MainActor.run {
                let manager = CBCentralManager(delegate: nil, queue: nil)
                self.lock.withLock { self.bluetoothManager = manager }
            }
            await settle()
        case .accessibility:
            let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            // macOS pyta tylko raz; po odmowie (albo przy wpisie starej kopii aplikacji) monit już się nie pokaże,
            // więc od razu otwieramy właściwy panel, gdzie można włączyć przełącznik albo usunąć i dodać wpis.
            if !AXIsProcessTrustedWithOptions(options) {
                await MainActor.run { _ = NSWorkspace.shared.open(AppPermission.accessibility.settingsURL) }
            }
        case .focus:
            await withCheckedContinuation { continuation in
                INFocusStatusCenter.default.requestAuthorization { _ in continuation.resume() }
            }
        case .notifications:
            guard bundleIdentifier != nil else { return }
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        case .automation, .automationFinder, .automationTV, .automationMusic:
            await Self.requestAutomation(target: permission.automationTarget ?? Self.automationTarget)
        case .fullDiskAccess:
            break                                              // brak monitu: użytkownik dodaje aplikację w Ustawieniach
        }
    }

    /// Monity lokalizacji i Bluetooth nie mają zwrotki: dajemy systemowi chwilę, żeby status zdążył się zmienić.
    private func settle() async { try? await Task.sleep(for: .milliseconds(600)) }

    public func reset(_ permission: AppPermission) async throws {
        guard let service = permission.tccService else { throw TCCResetError(message: L("ta zgoda nie ma usługi TCC")) }
        try await runTCC(service)
    }

    public func resetAll() async throws { try await runTCC("All") }

    private func runTCC(_ service: String) async throws {
        guard let bundle = bundleIdentifier else { throw TCCResetError(message: L("brak identyfikatora pakietu")) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                process.arguments = ["reset", service, bundle]          // bez powłoki: argumenty jako tablica
                let output = Pipe()
                process.standardOutput = output
                process.standardError = output
                do {
                    try process.run()
                    process.waitUntilExit()
                    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if process.terminationStatus == 0 {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: TCCResetError(message: text.isEmpty ? L("kod \(process.terminationStatus)") : text))
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
