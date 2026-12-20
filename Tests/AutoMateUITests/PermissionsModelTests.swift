import Foundation
import Testing

@testable import AutoMateUI

private final class FakePermissions: PermissionCatalog, @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [AppPermission: PermissionStatus]
    private(set) var requested: [AppPermission] = []
    private(set) var resets: [String] = []
    var bundleIdentifier: String? = "pl.automate.daemon"
    var resetFailure: String?

    init(_ statuses: [AppPermission: PermissionStatus] = [:]) { self.statuses = statuses }

    func status(_ permission: AppPermission) async -> PermissionStatus { lock.withLock { statuses[permission] ?? .unknown } }
    func set(_ permission: AppPermission, _ status: PermissionStatus) { lock.withLock { statuses[permission] = status } }

    func request(_ permission: AppPermission) async {
        lock.withLock { requested.append(permission) }
        set(permission, .granted)
    }
    func reset(_ permission: AppPermission) async throws {
        if let resetFailure { throw NSError(domain: "t", code: 1, userInfo: [NSLocalizedDescriptionKey: resetFailure]) }
        lock.withLock { resets.append(permission.tccService ?? "?") }
        set(permission, .notDetermined)
    }
    func resetAll() async throws {
        if let resetFailure { throw NSError(domain: "t", code: 1, userInfo: [NSLocalizedDescriptionKey: resetFailure]) }
        lock.withLock { resets.append("All") }
        for permission in AppPermission.allCases where permission.tccService != nil { set(permission, .notDetermined) }
    }
}

@MainActor @Suite struct PermissionsModelTests {
    @Test func listsEveryPermissionWithItsStatusAfterRefresh() async {
        let model = PermissionsModel(catalog: FakePermissions([.calendars: .granted, .location: .denied, .focus: .notDetermined]))
        #expect(model.rows.map(\.permission) == AppPermission.allCases)
        #expect(model.rows.allSatisfy { $0.status == .unknown })      // przed pierwszym odczytem
        await model.refresh()
        #expect(model.rows.first { $0.permission == .calendars }?.status == .granted)
        #expect(model.rows.first { $0.permission == .location }?.status == .denied)
        #expect(model.deniedCount == 1)
    }

    @Test func requestAvailabilityFollowsTheStatus() {
        func row(_ p: AppPermission, _ s: PermissionStatus) -> PermissionRow { PermissionRow(permission: p, status: s) }
        #expect(row(.calendars, .notDetermined).canRequest)
        #expect(!row(.calendars, .denied).canRequest)
        #expect(row(.accessibility, .denied).canRequest)                // system nie odróżnia „nie pytano” od odmowy
        #expect(!row(.calendars, .granted).canRequest && !row(.calendars, .granted).needsSettings)
        #expect(row(.calendars, .denied).needsSettings)
        #expect(row(.fullDiskAccess, .denied).needsSettings && !row(.fullDiskAccess, .denied).canRequest)
        #expect(row(.location, .granted).canReset == false)             // lokalizacji `tccutil` nie resetuje
        #expect(row(.calendars, .granted).canReset)
    }

    @Test func requestRefreshesAndNotifies() async {
        let catalog = FakePermissions([.calendars: .notDetermined])
        let changes = Counter()
        let model = PermissionsModel(catalog: catalog, onChanged: { changes.add() })
        await model.refresh()
        await model.request(.calendars)
        #expect(catalog.requested == [.calendars])
        #expect(model.rows.first { $0.permission == .calendars }?.status == .granted)
        #expect(changes.value == 1)
    }

    @Test func resetUsesTheTccServiceAndNotifies() async {
        let catalog = FakePermissions([.bluetooth: .granted])
        let changes = Counter()
        let model = PermissionsModel(catalog: catalog, onChanged: { changes.add() })
        await model.reset(.bluetooth)
        #expect(catalog.resets == ["BluetoothAlways"])
        #expect(model.rows.first { $0.permission == .bluetooth }?.status == .notDetermined)
        #expect(model.message?.contains("Bluetooth") == true)
        #expect(changes.value == 1)
    }

    @Test func permissionsWithoutATccServiceAreNeverResetByTheApp() async {
        let catalog = FakePermissions([.location: .granted])
        let model = PermissionsModel(catalog: catalog)
        await model.reset(.location)
        #expect(catalog.resets.isEmpty)
        #expect(model.message?.contains("Ustawieniach systemowych") == true)
    }

    @Test func resetNeedsAnAppBundleAndReportsFailures() async {
        let bare = FakePermissions()
        bare.bundleIdentifier = nil
        let model = PermissionsModel(catalog: bare)
        #expect(!model.canReset)
        await model.reset(.calendars)
        await model.resetAll()
        #expect(bare.resets.isEmpty)
        #expect(model.message?.contains(".app") == true)

        let failing = FakePermissions()
        failing.resetFailure = "odmowa"
        let second = PermissionsModel(catalog: failing)
        await second.resetAll()
        #expect(second.message?.contains("odmowa") == true)
    }

    @Test func resetAllCoversEveryResettablePermission() async {
        let catalog = FakePermissions(Dictionary(uniqueKeysWithValues: AppPermission.allCases.map { ($0, PermissionStatus.granted) }))
        let model = PermissionsModel(catalog: catalog)
        await model.resetAll()
        #expect(catalog.resets == ["All"])
        for row in model.rows where row.permission.tccService != nil { #expect(row.status == .notDetermined, "\(row.permission)") }
        for row in model.rows where row.permission.tccService == nil { #expect(row.status == .granted, "\(row.permission)") }
    }

    @Test func testNotificationAndRestartAreOptionalAndReported() async {
        let plain = PermissionsModel(catalog: FakePermissions())
        #expect(!plain.canSendTest && !plain.canRestart)

        let restarted = Counter()
        let model = PermissionsModel(catalog: FakePermissions(), sendTest: { }, restart: { restarted.add() })
        #expect(model.canSendTest && model.canRestart)
        await model.sendTestNotification()
        #expect(model.message?.contains("testowe") == true)
        model.restart()
        #expect(restarted.value == 1)

        struct Boom: Error {}
        let failing = PermissionsModel(catalog: FakePermissions(), sendTest: { throw Boom() })
        await failing.sendTestNotification()
        #expect(failing.message?.contains("Nie udało się") == true)
    }

    @Test func everyPermissionHasTextAndASettingsAddress() {
        for permission in AppPermission.allCases {
            #expect(!permission.title.isEmpty && !permission.purpose.isEmpty, "\(permission)")
            #expect(permission.settingsURL.scheme == "x-apple.systempreferences", "\(permission)")
        }
        // Wiersze „Automatyzacja” (System Events, Finder, TV, Muzyka) świadomie dzielą jedną usługę TCC (`AppleEvents`); reszta ma własne.
        let services = AppPermission.allCases.filter { $0.automationTarget == nil }.compactMap(\.tccService)
        #expect(Set(services).count == services.count)
        #expect(AppPermission.allCases.filter { $0.automationTarget != nil }.allSatisfy { $0.tccService == "AppleEvents" })
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
