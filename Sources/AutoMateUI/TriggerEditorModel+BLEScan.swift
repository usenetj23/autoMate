import AutoMateSources
import AutoMateTriggers
import Foundation

// „Wykryj urządzenia” w wyzwalaczu Bluetooth w zasięgu: wybór nazwy z wyniku skanowania.
extension TriggerEditorModel {
    /// Wybór z listy wpisuje nazwę urządzenia jako fragment do dopasowania.
    public func useNearbyDevice(_ device: BLEFound) { bleName = device.name }
}
