import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation

// Wi-Fi, USB, wolumeny, kamery, słońce, audio, folder i skrót klawiszowy: odczyty i zapisy dla widoków.
extension TriggerEditorModel {
    // MARK: - Listy wyboru (Wi-Fi, USB, wolumeny, kamery)

    /// Zaznaczone elementy listy wyboru; pusta lista znaczy „dowolny”.
    public var selectedChoices: [NamedRef] {
        switch draft.kind {
        case .wifi(let items), .usb(let items), .volume(let items), .camera(let items): items
        case .audioOutput(let spec): spec.devices
        case .messageReceived(let spec): spec.senders
        case .reminder(let spec): spec.lists
        default: []
        }
    }

    private func setSelectedChoices(_ items: [NamedRef]) {
        switch draft.kind {
        case .wifi: draft.kind = .wifi(networks: items)
        case .usb: draft.kind = .usb(devices: items)
        case .volume: draft.kind = .volume(volumes: items)
        case .messageReceived(let spec): draft.kind = .messageReceived(MessageSpec(senders: items, anySender: spec.anySender, text: spec.text))
        case .reminder(let spec): draft.kind = .reminder(ReminderSpec(lists: items, dayMinutes: spec.dayMinutes))
        case .camera: draft.kind = .camera(cameras: items)
        case .audioOutput(let spec): draft.kind = .audioOutput(AudioOutputSpec(kind: spec.kind, devices: items))
        default: break
        }
    }

    /// Elementy z systemu oraz zaznaczone wcześniej, których teraz nie ma (dysk bywa odłączony, to nie błąd).
    public var choiceRows: [ChoiceRow] {
        let selected = selectedChoices
        let ids = Set(selected.map(\.id))
        let known = Set(choices.map(\.id))
        let offline = selected.filter { !known.contains($0.id) }.map { ChoiceRow(ref: $0, isSelected: true) }
        return offline + choices.map { ChoiceRow(ref: $0, isSelected: ids.contains($0.id)) }
    }

    public func isChoiceAvailable(_ ref: NamedRef) -> Bool { choices.contains { $0.id == ref.id } }

    /// Wpis „~tekst” to dopasowanie po fragmencie nazwy, a nie konkretne urządzenie.
    public func isNamePattern(_ ref: NamedRef) -> Bool { ref.id.hasPrefix("~") }

    /// USB, dyski i kamery: dopasowanie po fragmencie nazwy (np. „Backup” łapie każdy dysk z tym słowem w nazwie).
    public func addNamePattern(_ text: String) {
        let pattern = text.trimmingCharacters(in: .whitespaces)
        guard ["usb", "volume", "camera", "messageReceived"].contains(draft.kind.typeName), !pattern.isEmpty else { return }
        let ref = NamedRef(id: "~" + pattern, name: draft.kind.typeName == "messageReceived" ? L("Nadawca zawiera „\(pattern)”") : L("Nazwa zawiera „\(pattern)”"))
        if !selectedChoices.contains(where: { $0.id == ref.id }) { toggleChoice(ref) }
    }

    /// Wpis „@kategoria” to kategoria urządzenia USB (klawiatura, mysz, dysk, kamera...).
    public func isCategory(_ ref: NamedRef) -> Bool { ref.id.hasPrefix("@") }

    public static func usbCategoryTitle(_ category: UsbCategory) -> String {
        switch category {
        case .keyboard: L("Klawiatura")
        case .mouse: L("Mysz")
        case .storage: L("Dysk USB")
        case .camera: L("Kamera")
        case .audio: L("Audio")
        case .phone: L("iPhone lub iPad")
        case .printer: L("Drukarka")
        case .other: L("Inne")
        }
    }

    /// USB: cała kategoria urządzeń zamiast konkretnego egzemplarza.
    public func addUSBCategory(_ category: UsbCategory) {
        guard case .usb = draft.kind else { return }
        let ref = NamedRef(id: "@" + category.rawValue, name: L("Kategoria: \(Self.usbCategoryTitle(category))"))
        if !selectedChoices.contains(where: { $0.id == ref.id }) { toggleChoice(ref) }
    }

    public func toggleChoice(_ ref: NamedRef) {
        let selected = selectedChoices
        setSelectedChoices(selected.contains { $0.id == ref.id } ? selected.filter { $0.id != ref.id } : selected + [ref])
    }

    /// Wi-Fi: sieć dopisana ręcznie (np. gdy lista znanych sieci jest pusta bez zgody na lokalizację).
    public func addWiFiNetwork(_ ssid: String) {
        let name = ssid.trimmingCharacters(in: .whitespaces)
        guard case .wifi(let networks) = draft.kind, !name.isEmpty, !networks.contains(where: { $0.id == name }) else { return }
        draft.kind = .wifi(networks: networks + [NamedRef(id: name, name: name)])
    }

    // MARK: - Słońce

    public var sunEvent: SunEvent {
        get {
            guard case .sun(let spec) = draft.kind else { return .sunset }
            return spec.event
        }
        set {
            guard case .sun(var spec) = draft.kind, spec.event != newValue else { return }
            let old: TriggerEvent = spec.event == .sunrise ? .sunrise : .sunset
            let new: TriggerEvent = newValue == .sunrise ? .sunrise : .sunset
            spec.event = newValue
            draft.kind = .sun(spec)
            // Zdarzenie to wschód albo zachód: zaznaczenie i osobna akcja przechodzą na nowe słowo.
            draft.events = [new]
            if let action = draft.eventActions.removeValue(forKey: old) { draft.eventActions[new] = action }
        }
    }

    /// Najbliższy termin liczy ta sama reguła co w demonie (`SunMoments`); bez lokalizacji nie ma go jak podać.
    public var nextSunFire: Date? {
        guard case .sun(let spec) = draft.kind, let coordinate = sunCoordinate else { return nil }
        return SunMoments(event: spec.event, offsetMinutes: spec.offsetMinutes, location: LocationBox(coordinate))
            .next(after: currentDate, calendar: .current)
    }

    public var nextSunFireText: String {
        if let next = nextSunFire { return L("Najbliższe odpalenie: \(whenText(next))") }
        return sunCoordinate == nil
            ? L("Lokalizacja nie jest jeszcze znana: zezwól autoMate na lokalizację, a godziny pojawią się tutaj.")
            : L("Słońce nie wschodzi lub nie zachodzi w tym miejscu o tej porze roku.")
    }

    // MARK: - Folder i skrót klawiszowy

    public var folderPath: String {
        get {
            guard case .folder(let path) = draft.kind else { return "" }
            return path
        }
        set {
            guard case .folder = draft.kind else { return }
            draft.kind = .folder(path: newValue)
        }
    }

    public var hotKey: HotKey? {
        get {
            guard case .hotkey(let key) = draft.kind, key.keyCode >= 0 else { return nil }
            return key
        }
        set {
            guard case .hotkey = draft.kind else { return }
            draft.kind = .hotkey(newValue ?? HotKey(keyCode: -1, modifiers: 0, label: ""))
        }
    }
}

// MARK: - Treść pliku

extension TriggerEditorModel {
    private var fileContentSpec: (path: String, pattern: TextPattern)? {
        guard case .fileContent(let path, let pattern) = draft.kind else { return nil }
        return (path, pattern)
    }

    public var contentPath: String {
        get { fileContentSpec?.path ?? "" }
        set {
            guard let spec = fileContentSpec else { return }
            draft.kind = .fileContent(path: newValue, pattern: spec.pattern)
        }
    }

    public var contentMode: TextPattern.Mode {
        get { fileContentSpec?.pattern.mode ?? .contains }
        set {
            guard let spec = fileContentSpec else { return }
            draft.kind = .fileContent(path: spec.path, pattern: TextPattern(mode: newValue, value: spec.pattern.value))
        }
    }

    public var contentValue: String {
        get { fileContentSpec?.pattern.value ?? "" }
        set {
            guard let spec = fileContentSpec else { return }
            draft.kind = .fileContent(path: spec.path, pattern: TextPattern(mode: spec.pattern.mode, value: newValue))
        }
    }
}

// MARK: - Bluetooth w zasięgu

extension TriggerEditorModel {
    /// Progi siły sygnału (dBm) z opisem odległości: RSSI zależy od urządzenia i otoczenia, więc to orientacyjne.
    public static let bleSignalPresets: [(label: String, rssi: Int)] = [
        (L("Bardzo blisko (≥ −55 dBm)"), -55), (L("W pokoju (≥ −70 dBm)"), -70),
        (L("W mieszkaniu (≥ −85 dBm)"), -85), (L("Cały zasięg (≥ −95 dBm)"), -95),
    ]

    private var bleMatch: BLENearbyMatch? {
        guard case .bleNearby(let match) = draft.kind else { return nil }
        return match
    }

    public var bleName: String {
        get { bleMatch?.namePart ?? "" }
        set {
            guard var match = bleMatch else { return }
            match.namePart = newValue
            draft.kind = .bleNearby(match)
        }
    }

    /// Zapisany próg może być spoza listy (plik wpisany ręcznie): lista pokazuje najbliższy, a zapis zmienia się dopiero po wyborze.
    public var bleSignal: Int {
        get {
            let stored = bleMatch?.minRSSI ?? -75
            return Self.bleSignalPresets.min { abs($0.rssi - stored) < abs($1.rssi - stored) }?.rssi ?? -75
        }
        set {
            guard var match = bleMatch else { return }
            match.minRSSI = newValue
            draft.kind = .bleNearby(match)
        }
    }
}
