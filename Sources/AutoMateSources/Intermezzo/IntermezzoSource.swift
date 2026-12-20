import AppKit
import Foundation
import IOKit.pwr_mgt
import AutoMateCore

/// Co z zewnątrz widać w Intermezzo: działa, trwa przerwa (nakładka), jest włączone czuwanie.
public struct IntermezzoState: Equatable, Sendable {
    public var running: Bool
    /// Surowy odczyt nakładki przerwy w tej chwili (źródło dodatkowo go potwierdza, zob. `IntermezzoSource`).
    public var breakVisible: Bool
    public var awake: Bool

    public init(running: Bool = false, breakVisible: Bool = false, awake: Bool = false) {
        self.running = running
        self.breakVisible = breakVisible
        self.awake = awake
    }
}

public protocol IntermezzoProbing: Sendable {
    func probe() -> IntermezzoState
}

/// `intermezzo.break` (trwa przerwa) i `intermezzo.awake` (czuwanie włączone przez użytkownika), komplet kluczy zawsze
/// publikowany; bez Intermezzo oba `false`. Na czas przerwy Intermezzo samo włącza czuwanie, więc dopóki nakładka jest
/// widoczna, `awake` zostaje przy wartości sprzed przerwy (przerwa nie jest „włączeniem czuwania”); odczyt czuwania
/// wraca po jej zakończeniu.
///
/// Intermezzo nie publikuje swojego stanu, więc źródło odczytuje go z zewnątrz, bez żadnych zgód:
/// czuwanie to aserty zasilania o nazwie „Intermezzo keep awake”, a przerwa to widoczne, duże okna procesu Intermezzo
/// na poziomie wygaszacza ekranu. **Czwarty wyjątek od zakazu odpytywania** (po skupieniu, bezczynności i zasobach):
/// brak sygnału zdarzeniowego, więc co `interval` (2 s), tylko gdy istnieje taki wyzwalacz.
/// Błysk przypomnienia (`FlashReminder`) używa tego samego poziomu okna co nakładka, ale trwa chwilę, więc przerwa jest
/// uznana dopiero po dwóch kolejnych odczytach (pierwszy odczyt po starcie źródła jest przyjmowany od razu, żeby start
/// w trakcie przerwy niczego nie odpalał). Koniec przerwy jest uznawany natychmiast.
public final class IntermezzoSource: EventSource, @unchecked Sendable {
    public let id = "intermezzo"
    public let provides: Set<StateKey> = ["intermezzo.*"]
    public let requires: Set<Permission> = []
    public let debounce: Duration = .zero

    public static let breakKey: StateKey = "intermezzo.break"
    public static let awakeKey: StateKey = "intermezzo.awake"

    private let probe: any IntermezzoProbing
    private let clock: any Clock<Duration>
    private let interval: Duration

    private let lock = NSLock()
    private var emit: (@Sendable (StateUpdate) -> Void)?
    private var published = IntermezzoState()
    private var breakConfirmed = false
    /// Czuwanie bez czuwania wymuszonego przez przerwę (to, co publikujemy).
    private var userAwake = false
    private var loop: Task<Void, Never>?

    public init(probe: any IntermezzoProbing, clock: any Clock<Duration> = ContinuousClock(), interval: Duration = .seconds(2)) {
        self.probe = probe
        self.clock = clock
        self.interval = interval
    }

    private var state: [StateKey: StateValue] {
        [Self.breakKey: .bool(breakConfirmed), Self.awakeKey: .bool(userAwake)]
    }

    public func start(emit: @escaping @Sendable (StateUpdate) -> Void) async throws {
        let first = probe.probe()
        let clock = self.clock                       // lokalna kopia: kompilator nie otwiera `any Clock` z właściwości
        lock.withLock {
            self.emit = emit
            published = first
            breakConfirmed = first.running && first.breakVisible
            // Start w trakcie przerwy: czuwanie nie jest rozstrzygalne (przerwa je wymusza), więc przyjmujemy „wyłączone”.
            userAwake = first.running && first.awake && !first.breakVisible
            loop?.cancel()
            loop = makeLoop(on: clock)
        }
    }

    public func stop() async {
        lock.withLock {
            loop?.cancel()
            loop = nil
            emit = nil
        }
    }

    public func snapshot() async -> [StateKey: StateValue] { lock.withLock { state } }

    /// Termin każdego odczytu liczony synchronicznie i przed samym odczytem (jak w `Coalescer`): kolejne wybudzenie nie
    /// zależy od tego, kiedy skończy się odczyt, więc testy z `ManualClock` są deterministyczne, a rytm nie dryfuje.
    private func makeLoop<C: Clock>(on clock: C) -> Task<Void, Never> where C.Duration == Duration {
        let interval = self.interval
        let deadline = clock.now.advanced(by: interval)
        return Task { [weak self, deadline] in
            var next = deadline
            while !Task.isCancelled {
                do { try await clock.sleep(until: next, tolerance: nil) } catch { return }
                // Po długim uśpieniu systemu nie nadrabiamy zaległych odczytów: jeden wystarczy.
                next = max(next.advanced(by: interval), clock.now)
                guard let source = self else { return }                  // bez właściciela pętla się kończy
                source.tick()
            }
        }
    }

    private func tick() {
        let current = probe.probe()
        lock.withLock {
            guard let emit else { return }
            let visible = current.running && current.breakVisible
            // Koniec przerwy od razu; początek dopiero, gdy nakładka jest widoczna drugi raz z rzędu.
            let confirmed = visible && published.breakVisible && published.running ? true : (visible ? breakConfirmed : false)
            // Przy widocznej nakładce czuwanie może pochodzić od przerwy: zostaje poprzednia wartość. Dotyczy to też
            // pierwszego odczytu nakładki (jeszcze niepotwierdzonej), bo czuwanie przerwy włącza się razem z nią.
            // Także pierwszy odczyt po końcu przerwy zostaje przy poprzedniej wartości: Intermezzo może zwolnić czuwanie
            // przerwy chwilę po zniknięciu nakładki, a odczyt w tym oknie dałby fałszywe zdarzenie.
            let awake = !current.running ? false : ((visible || published.breakVisible) ? userAwake : current.awake)
            let changed = confirmed != breakConfirmed || awake != userAwake
            published = IntermezzoState(running: current.running, breakVisible: visible, awake: awake)
            breakConfirmed = confirmed
            userAwake = awake
            if changed { emit(StateUpdate(set: state)) }
        }
    }
}

/// Odczyt z systemu: proces po bundle id, aserty zasilania (`IOPMCopyAssertionsByProcess`) i lista widocznych okien.
/// Nazwy okien nie są czytane (wymagałyby zgody na nagrywanie ekranu); wystarczą właściciel, poziom i rozmiar.
public struct SystemIntermezzoProbe: IntermezzoProbing {
    static let awakeAssertionName = "Intermezzo keep awake"
    /// Nakładka przerwy zasłania cały ekran; mniejsze okna na tym poziomie to nie przerwa.
    static let minOverlaySize = CGSize(width: 600, height: 400)

    public init() {}

    public func probe() -> IntermezzoState {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: IntermezzoCommand.bundleIdentifier)
            .first(where: { !$0.isTerminated })
        else { return IntermezzoState() }
        let pid = app.processIdentifier
        return IntermezzoState(running: true, breakVisible: Self.hasOverlay(pid: pid), awake: Self.holdsAwake(pid: pid))
    }

    static func holdsAwake(pid: pid_t) -> Bool {
        var raw: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&raw) == kIOReturnSuccess, let dict = raw?.takeRetainedValue() as? [Int: [[String: Any]]]
        else { return false }
        return dict[Int(pid)]?.contains { ($0[kIOPMAssertionNameKey as String] as? String) == awakeAssertionName } ?? false
    }

    static func hasOverlay(pid: pid_t) -> Bool {
        let level = Int(CGWindowLevelForKey(.screenSaverWindow))
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]) ?? []
        return list.contains { window in
            guard (window[kCGWindowOwnerPID as String] as? Int) == Int(pid),
                  (window[kCGWindowLayer as String] as? Int) == level,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return false }
            return rect.width >= minOverlaySize.width && rect.height >= minOverlaySize.height
        }
    }
}
