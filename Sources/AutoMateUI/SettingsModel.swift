import AutoMateCore
import AutoMateApp
import Foundation
import Observation

/// Zakładka ustawień.
enum SettingsTab: CaseIterable, Identifiable {
    case general, permissions, sync, ai, about
    var id: Self { self }

    var title: String {
        switch self {
        case .general: L("Ogólne")
        case .permissions: L("Uprawnienia")
        case .sync: L("Synchronizacja")
        case .ai: L("AI")
        case .about: L("O autoMate")
        }
    }
}

/// Ustawienia aplikacji; działania systemowe (otwieranie plików) wstrzykuje kontroler.
@MainActor @Observable
public final class SettingsModel {
    var tab = SettingsTab.general
    public private(set) var isLoginEnabled: Bool
    public private(set) var verbose: Bool
    public private(set) var error: String?
    /// Pływająca ikona zastępcza: `auto` (tylko gdy macOS zaparkował ikonę w pasku), `always`, `never`.
    public private(set) var chipMode: String
    public private(set) var barIconEnabled: Bool = (UserDefaults.standard.object(forKey: StatusChipMode.barIconKey) as? Bool) ?? true
    public let configPath: String
    public let logPath: String
    public let permissions: PermissionsModel

    @ObservationIgnored private let loginItem: LoginItem
    @ObservationIgnored private let onVerbose: (Bool) -> Void
    @ObservationIgnored private let openConfigFile: () -> Bool
    @ObservationIgnored private let openLogFile: () -> Bool
    @ObservationIgnored private let configExists: () -> Bool
    @ObservationIgnored private let onChipMode: () -> Void

    public init(
        loginItem: LoginItem, verbose: Bool, configPath: String, logPath: String,
        onVerbose: @escaping (Bool) -> Void,
        openConfig: @escaping () -> Bool, openLog: @escaping () -> Bool,
        configExists: @escaping () -> Bool = { true },
        permissions: PermissionsModel = PermissionsModel(catalog: UnavailablePermissionCatalog()),
        onChipMode: @escaping () -> Void = {}
    ) {
        self.onChipMode = onChipMode
        self.chipMode = StatusChipMode(stored: UserDefaults.standard.string(forKey: StatusChipMode.defaultsKey)).rawValue
        self.permissions = permissions
        self.loginItem = loginItem
        self.isLoginEnabled = loginItem.isEnabled
        self.verbose = verbose
        self.configPath = configPath
        self.logPath = logPath
        self.onVerbose = onVerbose
        self.openConfigFile = openConfig
        self.openLogFile = openLog
        self.configExists = configExists
    }

    /// Stan przełącznika zawsze odpowiada temu, co jest na dysku, także po porażce.
    public func setLoginEnabled(_ enabled: Bool) {
        do {
            if enabled { try loginItem.enable() } else { try loginItem.disable() }
            error = nil
        } catch {
            self.error = userMessage(error, prefix: L("Nie udało się zmienić startu przy logowaniu"))
        }
        isLoginEnabled = loginItem.isEnabled
    }

    public func setVerbose(_ enabled: Bool) {
        verbose = enabled
        onVerbose(enabled)
    }

    public static let chipModes = StatusChipMode.allCases.map(\.rawValue)

    public func setChipMode(_ mode: String) {
        let value = StatusChipMode(stored: mode)
        chipMode = value.rawValue
        UserDefaults.standard.set(value.rawValue, forKey: StatusChipMode.defaultsKey)
        onChipMode()
    }

    public func setBarIconEnabled(_ enabled: Bool) {
        barIconEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: StatusChipMode.barIconKey)
        onChipMode()
    }

    public func openConfig() {
        // GUI nigdy nie zapisuje `config.yaml`, więc szablonu nie zakłada: plik należy do użytkownika.
        guard configExists() else {
            error = L("Nie ma pliku \(configPath). Ręczne reguły są opcjonalne: utwórz ten plik, jeśli ich potrzebujesz.")
            return
        }
        error = openConfigFile() ? nil : L("Nie udało się otworzyć \(configPath).")
    }

    public func openLog() {
        error = openLogFile() ? nil : L("Nie ma jeszcze logu \(logPath). Powstaje przy pierwszym wpisie: włącz logowanie diagnostyczne.")
    }
}
