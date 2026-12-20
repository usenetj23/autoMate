import AutoMateApp
import AutoMateTriggers
import Foundation

/// Listy wyboru dla akcji Skrótów z tego samego katalogu systemu, który zasila formularze wyzwalaczy.
public struct SystemCatalogChoices: IntentChoiceProviding {
    private let catalog: any SystemCatalog

    public init(catalog: any SystemCatalog) { self.catalog = catalog }

    public func choices(_ kind: IntentChoiceKind) async -> [IntentChoice] {
        func map(_ refs: [NamedRef]) -> [IntentChoice] { refs.map { IntentChoice(id: $0.id, name: $0.name) } }
        switch kind {
        case .vpn: return ((try? await catalog.vpnServices()) ?? []).map { IntentChoice(id: $0.id, name: $0.name) }
        case .bluetooth: return map(await catalog.bluetoothDevices())
        case .usb: return map(await catalog.usbDevices())
        case .application: return map(await catalog.applications())
        case .wifi: return map(await catalog.wifiNetworks())
        case .audioOutput: return map(await catalog.audioOutputs())
        }
    }
}
