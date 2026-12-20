import Foundation

/// Odcisk pliku: zmiana któregokolwiek pola oznacza, że plik jest jeszcze zapisywany. Dla folderu odcisk obejmuje całą zawartość
/// (liczba elementów, suma rozmiarów, najnowsza modyfikacja), bo sama data folderu nie rośnie, gdy zmienia się plik w środku.
public struct FileFingerprint: Equatable, Hashable, Sendable {
    public var size: Int64
    /// Czas modyfikacji w mikrosekundach (nanosekundy z systemu plików nie przeżywają konwersji na `Date`).
    public var modifiedMicroseconds: Int64
    /// Liczba elementów w folderze; `nil` dla zwykłego pliku.
    public var entries: Int?

    public init(size: Int64, modifiedMicroseconds: Int64, entries: Int? = nil) {
        self.size = size
        self.modifiedMicroseconds = modifiedMicroseconds
        self.entries = entries
    }

    public init(snapshot: FileSnapshot, directoryContent: FileFingerprint? = nil) {
        if let directoryContent {
            self = directoryContent
        } else {
            self.init(
                size: snapshot.size ?? 0,
                modifiedMicroseconds: Int64(((snapshot.dateModified?.timeIntervalSince1970 ?? 0) * 1_000_000).rounded()), entries: nil)
        }
    }
}

/// Czy plik wygląda na skończony. Rozpoznajemy zapis w toku także wtedy, gdy rozmiar akurat nie rośnie (przerwa w transferze).
public enum Readiness: Equatable, Sendable {
    case ready
    case notReady(Reason)

    public enum Reason: Equatable, Sendable {
        /// Rozszerzenie pobierania w toku (`.crdownload`, `.download`, `.part`…).
        case downloadInProgress
        /// Data utworzenia z 1946 roku: Finder i AirDrop oznaczają tak plik, który jeszcze trwa kopiowanie.
        case copyInProgress
        /// Pusty plik z sąsiednim plikiem częściowym (Firefox zapisuje `plik.part` obok pustego `plik`).
        case emptyWithPartialSibling
        /// Pusty plik, który dopiero co powstał lub był ruszany: przeglądarka (Zen/Firefox) tworzy pusty plik o docelowej nazwie
        /// i podmienia go na gotowy dopiero po chwili, a `.part` pojawia się dopiero z pierwszymi danymi.
        case emptyAndFresh
    }
}

public enum FileReadiness {
    static let partialSuffixes = [".part", ".crdownload", ".download", ".partial", ".opdownload"]

    /// 1 stycznia 1946 w UTC; porównujemy z tolerancją doby, bo system pokazuje datę w strefie lokalnej.
    static let marker = Date(timeIntervalSince1970: -757_382_400)

    /// Jak długo pusty plik zwykły po ostatniej zmianie uznajemy za zapis, który jeszcze się nie zaczął.
    public static let emptyFreshWindow: TimeInterval = 30

    /// `siblingExists` odpowiada na pytanie „czy obok jest plik o takiej nazwie” (nazwa bez ścieżki, ten sam folder).
    /// `now` włącza ocenę świeżości pustego pliku (bez niego sprawdzany jest tylko sąsiedni plik częściowy).
    public static func assess(_ snapshot: FileSnapshot, now: Date? = nil, siblingExists: (String) -> Bool) -> Readiness {
        if SystemFileFilter.classify(name: snapshot.fileName) == .inProgress { return .notReady(.downloadInProgress) }
        if let created = snapshot.dateCreated, abs(created.timeIntervalSince(marker)) < 86_400 { return .notReady(.copyInProgress) }
        if !snapshot.isDirectory, snapshot.size == 0,
           partialSuffixes.contains(where: { siblingExists(snapshot.fileName + $0) }) { return .notReady(.emptyWithPartialSibling) }
        if let now, !snapshot.isDirectory, snapshot.size == 0,
           let changed = [snapshot.dateModified, snapshot.dateCreated].compactMap({ $0 }).max(),
           now.timeIntervalSince(changed) < emptyFreshWindow { return .notReady(.emptyAndFresh) }
        return .ready
    }
}

/// Czekanie, aż plik przestanie się zmieniać, zanim reguły go dotkną (bez tego reguła przenosi niedokończone pobranie albo kopiuje
/// plik w trakcie zapisu i zostawia puste duplikaty).
///
/// Czysty automat stanów: czas przekazywany jest jawnie, więc testy nie potrzebują zegara. Plik jest „spokojny”, gdy jego odcisk
/// jest taki sam przez `stableFor` (1 s). Plik, który nie wygląda na skończony (`Readiness.notReady`), sprawdzany jest
/// coraz rzadziej: 1, 2, 4… do 60 s, żeby zawieszony transfer nie obciążał systemu.
public final class FileSettler: @unchecked Sendable {
    public enum Decision: Equatable, Sendable {
        case settled
        /// Zajrzyj ponownie nie wcześniej niż o podanej chwili.
        case wait(until: Date, reason: WaitReason)
    }

    public enum WaitReason: Equatable, Sendable {
        case notReady(Readiness.Reason)
        /// Pierwsze spotkanie z plikiem albo odcisk się zmienił: trzeba zobaczyć go jeszcze raz.
        case changed
        /// Odcisk się nie zmienia, ale jeszcze nie przez cały wymagany czas.
        case stabilising
    }

    public static let maxBackoff: TimeInterval = 60

    private struct State {
        var fingerprint: FileFingerprint?
        var stableSince: Date?
        var notReadyAttempts = 0
    }

    private let stableFor: TimeInterval
    private let lock = NSLock()
    private var states: [String: State] = [:]

    public init(stableFor: TimeInterval = 1) { self.stableFor = stableFor }

    /// Ile ścieżek jest teraz w poczekalni (diagnostyka, testy).
    public var waitingCount: Int { lock.withLock { states.count } }

    /// Ocena jednego pliku w chwili `now`. `directoryContent` to odcisk całej zawartości dla folderu.
    public func check(
        _ snapshot: FileSnapshot, directoryContent: FileFingerprint? = nil, now: Date, siblingExists: (String) -> Bool
    ) -> Decision {
        let readiness = FileReadiness.assess(snapshot, now: now, siblingExists: siblingExists)
        return lock.withLock {
            var state = states[snapshot.path] ?? State()
            if case .notReady(let reason) = readiness {
                state.notReadyAttempts += 1
                state.fingerprint = nil
                state.stableSince = nil
                states[snapshot.path] = state
                let delay = min(pow(2, Double(state.notReadyAttempts - 1)), Self.maxBackoff)
                return .wait(until: now.addingTimeInterval(delay), reason: .notReady(reason))
            }
            state.notReadyAttempts = 0
            let fingerprint = FileFingerprint(snapshot: snapshot, directoryContent: directoryContent)
            if state.fingerprint != fingerprint {
                state.fingerprint = fingerprint
                state.stableSince = now
                states[snapshot.path] = state
                return .wait(until: now.addingTimeInterval(stableFor), reason: .changed)
            }
            let since = state.stableSince ?? now
            if now.timeIntervalSince(since) >= stableFor {
                states[snapshot.path] = nil
                return .settled
            }
            states[snapshot.path] = state
            return .wait(until: since.addingTimeInterval(stableFor), reason: .stabilising)
        }
    }

    /// Przestaje czekać na ścieżkę (plik zniknął, reguła wyłączona, folder wstrzymany).
    public func forget(_ path: String) { lock.withLock { states[path] = nil } }

    /// Pauza, wyłączenie albo usunięcie folderu: żadne czekanie nie może „dokończyć się” po fakcie i uruchomić reguł.
    public func forget(underFolder folder: String) {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        lock.withLock { states = states.filter { $0.key != folder && !$0.key.hasPrefix(prefix) } }
    }

    public func removeAll() { lock.withLock { states.removeAll() } }
}
