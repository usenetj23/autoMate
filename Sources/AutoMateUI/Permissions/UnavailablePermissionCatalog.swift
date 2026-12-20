import Foundation

/// Katalog zgód bez dostępu do systemu: wartość domyślna `SettingsModel` (testy) i miejsce na przyszłe zastosowania bez GUI.
public struct UnavailablePermissionCatalog: PermissionCatalog {
    public init() {}
    public var bundleIdentifier: String? { nil }
    public func status(_ permission: AppPermission) async -> PermissionStatus { .unknown }
    public func request(_ permission: AppPermission) async {}
    public func reset(_ permission: AppPermission) async throws {}
    public func resetAll() async throws {}
}
