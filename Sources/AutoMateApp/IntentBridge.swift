import AutoMateCore
import AutoMateFiles
import Foundation

/// Most między Skrótami (App Intents w pliku wykonywalnym) a działającą aplikacją: `main.swift` podpina te domknięcia, intencje je wołają.
/// Bez podpięcia (np. w testach) wszystko zwraca „niedostępne”.
public final class IntentBridge: @unchecked Sendable {
    public static let shared = IntentBridge()

    public struct TriggerInfo: Sendable, Equatable, Identifiable {
        public var id: UUID
        public var name: String
        public var enabled: Bool
        public init(id: UUID, name: String, enabled: Bool) { self.id = id; self.name = name; self.enabled = enabled }
    }

    public struct FolderInfo: Sendable, Equatable, Identifiable {
        public var id: UUID
        public var path: String
        public var enabled: Bool
        public var previewOnly: Bool
        public var ruleCount: Int
        public init(id: UUID, path: String, enabled: Bool, previewOnly: Bool, ruleCount: Int) {
            self.id = id; self.path = path; self.enabled = enabled; self.previewOnly = previewOnly; self.ruleCount = ruleCount
        }
    }

    private let lock = NSLock()
    private var _query: (@Sendable (Set<String>) async -> [String: StateValue])?
    private var _setPaused: (@Sendable (Bool) async -> Void)?
    private var _isPaused: (@Sendable () async -> Bool)?
    private var _triggers: (@Sendable () async -> [TriggerInfo])?
    private var _runTrigger: (@Sendable (UUID) async -> Bool)?
    private var _files: (any FileIntentServing)?
    private var _choices: (any IntentChoiceProviding)?

    public init() {}

    public var query: (@Sendable (Set<String>) async -> [String: StateValue])? {
        get { lock.withLock { _query } }
        set { lock.withLock { _query = newValue } }
    }
    public var setPaused: (@Sendable (Bool) async -> Void)? {
        get { lock.withLock { _setPaused } }
        set { lock.withLock { _setPaused = newValue } }
    }
    public var isPaused: (@Sendable () async -> Bool)? {
        get { lock.withLock { _isPaused } }
        set { lock.withLock { _isPaused = newValue } }
    }
    public var triggers: (@Sendable () async -> [TriggerInfo])? {
        get { lock.withLock { _triggers } }
        set { lock.withLock { _triggers = newValue } }
    }
    /// Uruchamia akcję wyzwalacza (jak „Uruchom teraz” w GUI); `false`, gdy wyzwalacza nie ma.
    public var runTrigger: (@Sendable (UUID) async -> Bool)? {
        get { lock.withLock { _runTrigger } }
        set { lock.withLock { _runTrigger = newValue } }
    }
    /// Listy wyboru dla parametrów akcji Skrótów (VPN, urządzenia, aplikacje…), żeby użytkownik wybierał z listy zamiast wpisywać tekst.
    public var choices: (any IntentChoiceProviding)? {
        get { lock.withLock { _choices } }
        set { lock.withLock { _choices = newValue } }
    }
    public var files: (any FileIntentServing)? {
        get { lock.withLock { _files } }
        set { lock.withLock { _files = newValue } }
    }

    /// Jedna wartość stanu albo `nil` (źródło niedostępne, brak zgody, wstrzymanie).
    public func value(_ key: String) async -> StateValue? { await query?([key])[key] }
}

/// Reguły plikowe widziane ze Skrótów (z pomysłów Hazela). Wszystkie operacje szanują tryb podglądu folderu; ze Skrótów nie da się
/// go wyłączyć (tylko włączyć), a import ani kasowanie reguł nie są wystawione.
public protocol FileIntentServing: Sendable {
    func folders() async -> [IntentBridge.FolderInfo]
    /// Reguły na całym folderze; `preview` wymusza podgląd. Zwraca opis wyniku.
    func run(folderID: UUID, preview: Bool) async -> String
    /// Reguły folderu na wskazanych plikach. Zwraca opis wyniku.
    func process(paths: [String], folderID: UUID?, preview: Bool) async -> String
    func setFolderEnabled(_ id: UUID, _ enabled: Bool) async throws
    func setFolderPreviewOnly(_ id: UUID) async throws
    func recentActions(limit: Int) async -> [String]
    /// Cofa ostatnią partię; zwraca opis.
    func undoLastBatch() async -> String
    func status() async -> String
}

/// Rodzaj listy wyboru dla parametrów akcji Skrótów.
public enum IntentChoiceKind: Sendable {
    case vpn, bluetooth, usb, application, wifi, audioOutput
}

public struct IntentChoice: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

public protocol IntentChoiceProviding: Sendable {
    func choices(_ kind: IntentChoiceKind) async -> [IntentChoice]
}
