import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import Foundation

// Muzyka, mysz, kamera lub mikrofon, połączenie, bezczynność, liczba monitorów, wyjście audio i obciążenie systemu.
extension TriggerEditorModel {
    // MARK: - Muzyka

    private var musicSpec: MusicSpec? {
        get {
            guard case .music(let spec) = draft.kind else { return nil }
            return spec
        }
        set {
            if let newValue { draft.kind = .music(newValue) }
        }
    }

    public var musicField: MusicField {
        get { musicSpec?.field ?? .title }
        set {
            guard var spec = musicSpec else { return }
            spec.field = newValue
            musicSpec = spec
        }
    }

    public var musicMode: TextPattern.Mode {
        get { musicSpec?.pattern.mode ?? .contains }
        set {
            guard var spec = musicSpec else { return }
            spec.pattern.mode = newValue
            musicSpec = spec
        }
    }

    public var musicValue: String {
        get { musicSpec?.pattern.value ?? "" }
        set {
            guard var spec = musicSpec else { return }
            spec.pattern.value = newValue
            musicSpec = spec
        }
    }

    // MARK: - Mysz

    public var mouseButton: Int {
        get {
            guard case .mouse(let match) = draft.kind else { return 0 }
            return match.button
        }
        set {
            guard case .mouse(var match) = draft.kind else { return }
            match.button = newValue
            draft.kind = .mouse(match)
        }
    }

    public func isMouseModifierOn(_ modifier: Int) -> Bool {
        guard case .mouse(let match) = draft.kind else { return false }
        return match.modifiers & modifier != 0
    }

    public func toggleMouseModifier(_ modifier: Int) {
        guard case .mouse(var match) = draft.kind else { return }
        match.modifiers ^= modifier
        draft.kind = .mouse(match)
    }

    // MARK: - Kamera lub mikrofon, połączenie

    public var captureKind: CaptureKind {
        get {
            guard case .capture(let kind) = draft.kind else { return .either }
            return kind
        }
        set {
            if case .capture = draft.kind { draft.kind = .capture(newValue) }
        }
    }

    public var networkInterface: NetworkInterfaceKind {
        get {
            guard case .network(let interface) = draft.kind else { return .internet }
            return interface
        }
        set {
            if case .network = draft.kind { draft.kind = .network(newValue) }
        }
    }

    // MARK: - Wyjście audio

    public var audioOutputKind: AudioOutputKind {
        get {
            guard case .audioOutput(let spec) = draft.kind else { return .any }
            return spec.kind
        }
        set {
            guard case .audioOutput(var spec) = draft.kind else { return }
            spec.kind = newValue
            draft.kind = .audioOutput(spec)
        }
    }

    // MARK: - Obciążenie systemu

    public var pressureMetric: PressureMetric {
        get {
            guard case .pressure(let spec) = draft.kind else { return .thermal }
            return spec.metric
        }
        set {
            guard case .pressure(var spec) = draft.kind, spec.metric != newValue else { return }
            spec.metric = newValue
            // Poziomy obu wskaźników mają różny zakres: wartość spoza zakresu zastępuje poziom najniższy, który ma sens.
            if !PressureSpec.levels(newValue).contains(spec.level) { spec.level = PressureSpec.levels(newValue).upperBound }
            draft.kind = .pressure(spec)
        }
    }

    public var pressureLevel: Int {
        get {
            guard case .pressure(let spec) = draft.kind else { return 1 }
            return spec.level
        }
        set {
            guard case .pressure(var spec) = draft.kind else { return }
            spec.level = newValue
            draft.kind = .pressure(spec)
        }
    }

    // MARK: - Wolna pamięć i dysk

    public var resourceMetric: ResourceMetric {
        get {
            guard case .resource(let spec) = draft.kind else { return .freeDisk }
            return spec.metric
        }
        set {
            guard case .resource(var spec) = draft.kind, spec.metric != newValue else { return }
            spec.metric = newValue
            // Pamięć to procenty (1…99), dysk to GB: próg spoza nowego zakresu zastępuje rozsądna wartość domyślna.
            if !ResourceSpec.limits(newValue).contains(spec.threshold) { spec.threshold = newValue == .freeMemory ? 10 : 20 }
            draft.kind = .resource(spec)
        }
    }

    public static func pressureLevelName(_ metric: PressureMetric, _ level: Int) -> String {
        switch (metric, level) {
        case (.thermal, 1): L("Podwyższony")
        case (.thermal, 2): L("Poważny")
        case (.thermal, 3): L("Krytyczny")
        case (.memory, 1): L("Ostrzeżenie")
        case (.memory, 2): L("Krytyczna")
        default: "\(level)"
        }
    }
}

// MARK: - Miejsce

extension TriggerEditorModel {
    public var placeRegion: PlaceRegion {
        guard case .place(let region) = draft.kind else { return PlaceRegion(latitude: 0, longitude: 0, radius: 200) }
        return region
    }

    /// Tekst pola współrzędnej: wpisany, a bez edycji wartość ze szkicu (puste, dopóki środek nie jest ustawiony).
    public func decimalText(_ field: DecimalField) -> String {
        if let text = decimalTexts[field] { return text }
        let region = placeRegion
        let value = field == .placeLatitude ? region.latitude : region.longitude
        return region.latitude == 0 && region.longitude == 0 ? "" : DecimalInput.text(value)
    }

    public func setDecimalText(_ text: String, for field: DecimalField) {
        decimalTexts[field] = text
        guard case .place(var region) = draft.kind else { return }
        switch DecimalInput.parse(text, field: field) {
        case .invalid: return
        case .empty:
            if field == .placeLatitude { region.latitude = 0 } else { region.longitude = 0 }
        case .value(let number):
            if field == .placeLatitude { region.latitude = number } else { region.longitude = number }
        }
        draft.kind = .place(region)
    }

    var decimalProblems: [String] {
        var out = DecimalField.allCases.compactMap { field -> String? in
            guard let text = decimalTexts[field], case .invalid(let message) = DecimalInput.parse(text, field: field) else { return nil }
            return message
        }
        // Puste pole współrzędnej daje w szkicu 0, więc przy drugiej współrzędnej ustawionej wyglądałoby na poprawne i zapisałoby
        // południk albo równik, którego nikt nie wpisał. Jedno pole puste przy drugim niepustym to błąd; obydwa puste to
        // „nieustawione” (zgłasza to walidacja miejsca).
        func isEmpty(_ field: DecimalField) -> Bool {
            DecimalInput.parse(decimalText(field), field: field) == .empty
        }
        let latEmpty = isEmpty(.placeLatitude), lonEmpty = isEmpty(.placeLongitude)
        if latEmpty != lonEmpty, decimalTexts[latEmpty ? .placeLatitude : .placeLongitude] != nil {
            out.append(L("Pole „\((latEmpty ? DecimalField.placeLatitude : .placeLongitude).label)” jest puste: podaj obie współrzędne."))
        }
        return out
    }

    /// Środek wskazany na mapie: współrzędne z kliknięcia mogą wyjść poza zakres (mapa zawija długość), więc trafiają
    /// do szkicu dopiero po normalizacji; punkt (0, 0) to „nieustawiony”, więc nie jest przyjmowany.
    public func setPlaceCenter(latitude: Double, longitude: Double) {
        guard case .place(var region) = draft.kind, latitude.isFinite, longitude.isFinite else { return }
        // Wartość w zakresie zostaje bez zmian (przeliczenie dodałoby błąd zaokrąglenia), zawija się tylko to, co poza nim.
        var lon = longitude
        if !(-180...180).contains(lon) {
            let wrapped = (lon + 180).truncatingRemainder(dividingBy: 360)
            lon = (wrapped < 0 ? wrapped + 360 : wrapped) - 180
        }
        let lat = min(90, max(-90, latitude))
        guard !(lat == 0 && lon == 0) else { return }
        region.latitude = lat
        region.longitude = lon
        draft.kind = .place(region)
        decimalTexts = [:]
    }

    /// „Użyj bieżącej lokalizacji”: ostatnia znana pozycja z `LocationService`.
    public var hasKnownLocation: Bool { sunCoordinate != nil }
    var knownCoordinate: (latitude: Double, longitude: Double)? { sunCoordinate.map { ($0.latitude, $0.longitude) } }

    public func useCurrentLocation() {
        guard case .place(var region) = draft.kind, let coordinate = sunCoordinate else { return }
        region.latitude = coordinate.latitude
        region.longitude = coordinate.longitude
        draft.kind = .place(region)
        decimalTexts = [:]
    }
}
