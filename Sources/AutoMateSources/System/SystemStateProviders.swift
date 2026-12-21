import AppKit
import CoreGraphics
import Darwin
import Foundation
import IOKit
import AutoMateCore

// Dostawcy systemowi bez testów jednostkowych; sprawdzani na żywo (CLAUDE.md).

/// Wspólna obsługa: zapamiętany `onChange` i obserwatory do zdjęcia w `stop()`.
public class ObservingProvider: @unchecked Sendable {
    let lock = NSLock()
    var onChange: (@Sendable () -> Void)?
    private var observers: [(NotificationCenter, any NSObjectProtocol)] = []

    public init() {}

    func observe(_ center: NotificationCenter, _ name: Notification.Name, _ handler: @escaping @Sendable (Notification) -> Void) {
        let token = (center as? DistributedNotificationCenter)?.addImmediateObserver(forName: name, using: handler)
            ?? center.addObserver(forName: name, object: nil, queue: nil, using: handler)
        lock.withLock { observers.append((center, token)) }
    }

    func changed() { lock.withLock { onChange }?() }

    public func stop() {
        let old = lock.withLock {
            defer { observers = []; onChange = nil }
            return observers
        }
        for (center, token) in old { center.removeObserver(token) }
    }
}

/// `screen.locked`: stan początkowy z sesji, potem z powiadomień (słownik sesji potrafi się spóźnić).
public final class SystemScreenLockProvider: ObservingProvider, SystemStateProviding, @unchecked Sendable {
    private var locked = false

    public override init() { super.init() }

    public func state() -> [StateKey: StateValue] {
        [SystemStateKeys.screenLocked: .bool(lock.withLock { locked })]
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        lock.withLock { self.onChange = onChange }
        // Najpierw obserwatory, potem odczyt stanu początkowego: blokada w międzyczasie nie może zostać pominięta.
        let center = DistributedNotificationCenter.default()
        observe(center, Notification.Name("com.apple.screenIsLocked")) { [weak self] _ in self?.set(true) }
        observe(center, Notification.Name("com.apple.screenIsUnlocked")) { [weak self] _ in self?.set(false) }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let initial = (session?["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false
        lock.withLock { locked = initial }
    }

    private func set(_ value: Bool) {
        lock.withLock { locked = value }
        changed()
    }
}

/// `appearance.mode`: `dark` albo `light`.
public final class SystemAppearanceProvider: ObservingProvider, SystemStateProviding, @unchecked Sendable {
    public override init() { super.init() }

    public func state() -> [StateKey: StateValue] {
        let key = "AppleInterfaceStyle" as CFString
        // Bez synchronizacji odczyt po powiadomieniu zwraca wartość z pamięci podręcznej.
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let style = CFPreferencesCopyAppValue(key, kCFPreferencesAnyApplication) as? String
        return [SystemStateKeys.appearanceMode: .string(style == "Dark" ? "dark" : "light")]
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        lock.withLock { self.onChange = onChange }
        observe(DistributedNotificationCenter.default(), Notification.Name("AppleInterfaceThemeChangedNotification")) { [weak self] _ in
            self?.changed()
        }
    }
}

/// `sleep.sleep_count`, `sleep.wake_count`.
public final class SystemSleepProvider: ObservingProvider, SystemStateProviding, @unchecked Sendable {
    private var sleeps = 0
    private var wakes = 0

    public override init() { super.init() }

    public func state() -> [StateKey: StateValue] {
        lock.withLock { [SystemStateKeys.sleepCount: .int(sleeps), SystemStateKeys.wakeCount: .int(wakes)] }
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        lock.withLock { self.onChange = onChange }
        let center = NSWorkspace.shared.notificationCenter
        observe(center, NSWorkspace.willSleepNotification) { [weak self] _ in self?.bump(wake: false) }
        observe(center, NSWorkspace.didWakeNotification) { [weak self] _ in self?.bump(wake: true) }
    }

    private func bump(wake: Bool) {
        lock.withLock { if wake { wakes += 1 } else { sleeps += 1 } }
        changed()
    }
}

/// `session.login_count`, `session.logout_count`. Wylogowanie to też restart i wyłączenie: system nie rozróżnia.
public final class SystemSessionProvider: ObservingProvider, SystemStateProviding, @unchecked Sendable {
    private static let handledKey = "session.handledLogin"
    /// Licznik musi urosnąć już po tym, jak silniki przyjmą bazę stanu.
    private static let loginDelay: TimeInterval = 3

    private var logins = 0
    private var logouts = 0

    public override init() { super.init() }

    public func state() -> [StateKey: StateValue] {
        lock.withLock { [SystemStateKeys.loginCount: .int(logins), SystemStateKeys.logoutCount: .int(logouts)] }
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        lock.withLock { self.onChange = onChange }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willPowerOffNotification) { [weak self] _ in
            self?.lock.withLock { self?.logouts += 1 }
            self?.changed()
        }
        let login = Self.consoleLoginDate()
        let defaults = UserDefaults.standard
        let handled = defaults.object(forKey: Self.handledKey) as? Date
        guard SessionLogin.shouldFire(login: login, handled: handled, now: Date()) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.loginDelay) { [weak self] in
            // Znacznik zapisujemy dopiero przy faktycznym odpaleniu: zatrzymanie źródła w tych 3 s (wymiana demona) nie może
            // „zużyć” logowania, którego nikt nie zobaczył.
            // Ponowny start w tych 3 s planuje drugi blok: tylko pierwszy liczy logowanie (sprawdzenie i zapis na głównym wątku).
            guard let self, self.lock.withLock({ self.onChange != nil }),
                  defaults.object(forKey: Self.handledKey) as? Date != login else { return }
            defaults.set(login, forKey: Self.handledKey)
            self.lock.withLock { self.logins += 1 }
            self.changed()
        }
    }

    /// Ostatnie logowanie użytkownika na konsoli (utmpx).
    static func consoleLoginDate() -> Date? {
        let user = NSUserName()
        var latest: Date?
        setutxent()
        defer { endutxent() }
        while let entry = getutxent() {
            let record = entry.pointee
            guard record.ut_type == USER_PROCESS else { continue }
            let name = withUnsafeBytes(of: record.ut_user) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let line = withUnsafeBytes(of: record.ut_line) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard name == user, line == "console" else { continue }
            let date = Date(timeIntervalSince1970: TimeInterval(record.ut_tv.tv_sec))
            if latest.map({ date > $0 }) ?? true { latest = date }
        }
        return latest
    }
}

/// `lid.closed`. Mac bez klapy: `unavailable`, wyzwalacz zgłasza status zamiast udawać, że działa.
public final class SystemLidProvider: SystemStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var port: IONotificationPortRef?
    private var notification: io_object_t = 0
    private var onChange: (@Sendable () -> Void)?
    /// Callbacki IOKit idą przez tę kolejkę szeregową: zwolnienie `self` po `stop()` też, więc następuje po wszystkich już
    /// zakolejkowanych callbackach (na kolejce współbieżnej mogłyby jeszcze działać na zwolnionym obiekcie).
    private let callbackQueue = DispatchQueue(label: "pl.automate.lid")

    public init() {}

    private static func rootDomain() -> io_service_t {
        IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    }

    private static func readClosed() -> Bool? {
        let root = rootDomain()
        guard root != 0 else { return nil }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? Bool
    }

    public func state() -> [StateKey: StateValue] {
        Self.readClosed().map { [SystemStateKeys.lidClosed: .bool($0)] } ?? [:]
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        guard Self.readClosed() != nil else { throw SourceError.unavailable(L("ten Mac nie ma klapy")) }
        stop()
        let root = Self.rootDomain()
        defer { IOObjectRelease(root) }
        guard let newPort = IONotificationPortCreate(kIOMainPortDefault) else {
            throw SourceError.unavailable(L("nie można nasłuchiwać stanu klapy"))
        }
        IONotificationPortSetDispatchQueue(newPort, callbackQueue)
        var newNotification: io_object_t = 0
        let refcon = Unmanaged.passRetained(self).toOpaque()                   // zwalniane w `stop()` albo przy porażce niżej
        let result = IOServiceAddInterestNotification(
            newPort, root, kIOGeneralInterest,
            { refcon, _, _, _ in
                guard let refcon else { return }
                Unmanaged<SystemLidProvider>.fromOpaque(refcon).takeUnretainedValue().changed()
            },
            refcon, &newNotification)
        guard result == KERN_SUCCESS else {
            IONotificationPortDestroy(newPort)
            callbackQueue.async { Unmanaged<SystemLidProvider>.fromOpaque(refcon).release() }
            throw SourceError.unavailable(L("nie można nasłuchiwać stanu klapy"))
        }
        lock.withLock {
            port = newPort
            notification = newNotification
            self.onChange = onChange
        }
    }

    private func changed() { lock.withLock { onChange }?() }

    public func stop() {
        let (oldPort, oldNotification) = lock.withLock {
            defer { port = nil; notification = 0; onChange = nil }
            return (port, notification)
        }
        if oldNotification != 0 { IOObjectRelease(oldNotification) }
        if let oldPort {
            IONotificationPortDestroy(oldPort)
            let refcon = Unmanaged.passUnretained(self).toOpaque()
            callbackQueue.async { Unmanaged<SystemLidProvider>.fromOpaque(refcon).release() }   // równoważy `passRetained`
        }
    }
}

/// `monitor.connected`: zbiór `uuid\tnazwa`. Nazwy zna tylko `NSScreen`, który wymaga głównego wątku.
public final class SystemMonitorProvider: SystemStateProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var onChange: (@Sendable () -> Void)?
    private var registered = false

    public init() {}

    public func state() -> [StateKey: StateValue] {
        [SystemStateKeys.monitors: .set(Set(Self.connected().map { MonitorElement.encode(uuid: $0.id, name: $0.name) }))]
    }

    /// Monitory podłączone teraz: `id` = UUID wyświetlacza (stały między podłączeniami).
    public static func connected() -> [(id: String, name: String)] {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return [] }
        let names = screenNames()
        return displays.prefix(Int(count)).compactMap { display in
            guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue(),
                  let text = CFUUIDCreateString(nil, uuid) as String? else { return nil }
            return (text, names[display] ?? L("Monitor \(display)"))
        }
    }

    private static func screenNames() -> [CGDirectDisplayID: String] {
        let read = { () -> [CGDirectDisplayID: String] in
            var out: [CGDirectDisplayID: String] = [:]
            for screen in NSScreen.screens {
                if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                    out[number.uint32Value] = screen.localizedName
                }
            }
            return out
        }
        return Thread.isMainThread ? read() : DispatchQueue.main.sync(execute: read)
    }

    /// Jedna funkcja dla rejestracji i wyrejestrowania: CoreGraphics szuka pary (funkcja, wskaźnik), a dwa osobne literały
    /// domknięcia to dwie różne funkcje, więc `Remove` niczego by nie znalazło i callback zostawałby po zwolnieniu dostawcy.
    private static let reconfigurationCallback: CGDisplayReconfigurationCallBack = { _, flags, refcon in
        guard !flags.contains(.beginConfigurationFlag), let refcon else { return }
        Unmanaged<SystemMonitorProvider>.fromOpaque(refcon).takeUnretainedValue().changed()
    }

    public func start(onChange: @escaping @Sendable () -> Void) throws {
        stop()
        // Retained na czas rejestracji: callback może jeszcze działać, gdy dostawca traci ostatnią referencję.
        let refcon = Unmanaged.passRetained(self).toOpaque()
        let result = CGDisplayRegisterReconfigurationCallback(Self.reconfigurationCallback, refcon)
        guard result == .success else {
            Unmanaged<SystemMonitorProvider>.fromOpaque(refcon).release()
            throw SourceError.unavailable(L("nie można nasłuchiwać zmian monitorów"))
        }
        lock.withLock {
            self.onChange = onChange
            registered = true
        }
    }

    /// Stan monitorów liczy źródło od razu po sygnale, a `NSScreen` w trakcie rekonfiguracji bywa nieaktualny (świeży monitor
    /// dostawał nazwę zapasową do następnej zmiany). Sygnał opóźniamy, a serię callbacków zwijamy w jeden.
    private static let settleDelay: TimeInterval = 0.8
    private var settlePending = false

    private func changed() {
        let schedule = lock.withLock { () -> Bool in
            guard !settlePending else { return false }
            settlePending = true
            return true
        }
        guard schedule else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.settleDelay) { [weak self] in
            guard let self else { return }
            let notify = self.lock.withLock { () -> (@Sendable () -> Void)? in
                self.settlePending = false
                return self.onChange
            }
            notify?()
        }
    }

    public func stop() {
        let wasRegistered = lock.withLock {
            defer { registered = false; onChange = nil }
            return registered
        }
        guard wasRegistered else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        if CGDisplayRemoveReconfigurationCallback(Self.reconfigurationCallback, refcon) == .success {
            Unmanaged<SystemMonitorProvider>.fromOpaque(refcon).release()    // równoważy `passRetained` ze `start`
        }
    }
}
