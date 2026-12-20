import AutoMateCore
import Foundation
import Observation

/// Zakładka „Uprawnienia”: lista zgód ze statusami, prośba o zgodę, reset (`tccutil`) i odświeżanie po powrocie do aplikacji.
@MainActor @Observable
public final class PermissionsModel {
    public private(set) var rows: [PermissionRow]
    public private(set) var message: String?
    public private(set) var isBusy = false

    @ObservationIgnored private let catalog: any PermissionCatalog
    @ObservationIgnored private let onChanged: @MainActor () -> Void
    @ObservationIgnored private let sendTest: (@MainActor () async throws -> Void)?
    @ObservationIgnored private let restartApp: (@MainActor () -> Void)?

    /// `onChanged` wołany po każdej zmianie zgody (prośba, reset): kontroler ponawia nieudane źródła.
    /// `sendTest` wysyła powiadomienie testowe, `restart` uruchamia aplikację od nowa (macOS często pokazuje nową zgodę
    /// dopiero świeżo uruchomionej aplikacji).
    public init(
        catalog: any PermissionCatalog, sendTest: (@MainActor () async throws -> Void)? = nil,
        restart: (@MainActor () -> Void)? = nil, onChanged: @escaping @MainActor () -> Void = {}
    ) {
        self.catalog = catalog
        self.sendTest = sendTest
        self.restartApp = restart
        self.onChanged = onChanged
        self.rows = AppPermission.allCases.map { PermissionRow(permission: $0, status: .unknown) }
    }

    public var bundleIdentifier: String? { catalog.bundleIdentifier }

    /// Reset działa tylko dla pakietu .app: `tccutil` potrzebuje identyfikatora pakietu.
    public var canReset: Bool { catalog.bundleIdentifier != nil }

    public var deniedCount: Int { rows.filter { $0.status == .denied }.count }

    public var canSendTest: Bool { sendTest != nil }
    var restartAction: (@MainActor () -> Void)? { restartApp }
    public var canRestart: Bool { restartApp != nil }

    public func sendTestNotification() async {
        guard let sendTest else { return }
        do {
            try await sendTest()
            message = L("Wysłano powiadomienie testowe.")
        } catch {
            message = L("Nie udało się wysłać powiadomienia testowego: \(error.localizedDescription)")
        }
    }

    public func restart() { restartApp?() }

    public func refresh() async {
        var updated: [PermissionRow] = []
        for permission in AppPermission.allCases {
            updated.append(PermissionRow(permission: permission, status: await catalog.status(permission)))
        }
        rows = updated
    }

    public func request(_ permission: AppPermission) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        await catalog.request(permission)
        message = nil
        await refresh()
        onChanged()
    }

    public func reset(_ permission: AppPermission) async {
        guard !isBusy else { return }
        guard permission.tccService != nil else {
            message = L("System nie pozwala zresetować tej zgody z aplikacji. Zmień ją w Ustawieniach systemowych.")
            return
        }
        guard canReset else {
            message = L("Reset działa tylko dla aplikacji uruchomionej jako pakiet .app.")
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            try await catalog.reset(permission)
            message = L("Zresetowano: \(permission.title). Przy następnym użyciu system zapyta ponownie.")
        } catch {
            message = L("Nie udało się zresetować (\(permission.title)): \(error.localizedDescription)")
        }
        await refresh()
        onChanged()
    }

    public func resetAll() async {
        guard !isBusy else { return }
        guard canReset else {
            message = L("Reset działa tylko dla aplikacji uruchomionej jako pakiet .app.")
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            try await catalog.resetAll()
            message = L("Zresetowano wszystkie zgody, które da się zresetować. Lokalizację i powiadomienia zmienisz w Ustawieniach systemowych.")
        } catch {
            message = L("Nie udało się zresetować zgód: \(error.localizedDescription)")
        }
        await refresh()
        onChanged()
    }
}
