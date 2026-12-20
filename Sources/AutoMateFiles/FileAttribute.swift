import AutoMateCore
import Foundation

/// Atrybut pliku, na którym opiera się warunek reguły. Lista odpowiada temu, czego używają reguły Hazela użytkownika
/// (zob. specyfikację), z dodatkami z Forela (komentarz, adres pobrania, zablokowany).
public enum FileAttribute: String, CaseIterable, Sendable, Codable {
    /// Nazwa bez rozszerzenia.
    case name
    /// Nazwa z rozszerzeniem (`plik.txt`).
    case fileName
    case fileExtension
    /// Rodzaj: zgodność z typem UTI (`public.image`) albo nazwa rodzaju (np. „Disk Image”).
    case kind
    case size
    case dateAdded, dateCreated, dateModified, dateLastOpened
    /// Data zrobienia zdjęcia z EXIF (`DateTimeOriginal` + przesunięcie strefy); tylko obrazy z danymi EXIF.
    case dateTaken
    /// Kiedy plik ostatnio pasował do tej reguły (stan silnika, nie atrybut pliku); puste, gdy jeszcze nie pasował.
    case dateLastMatched
    case tags
    case colorLabel
    case comment
    case isLocked
    /// Adres, z którego plik pobrano (`kMDItemWhereFroms`).
    case sourceURL
    /// Treść pliku: tekst, warstwa tekstowa PDF albo tekst rozpoznany (OCR) z obrazu. Odczytywana tylko wtedy, gdy jakaś reguła o to pyta.
    case contents
    /// „Każdy plik”: zawsze prawda (jak „Any File” w Hazelu); przydatne w grupach „którykolwiek”/„żaden”.
    case anyFile
    /// Pora dnia w chwili oceny (minuty od północy): „po godzinie”, „przed godziną”.
    case currentTime
    /// Głębokość pliku względem obserwowanego folderu (0 = bezpośrednio w nim).
    case subfolderDepth
    /// Liczba elementów w folderze (tylko foldery; plik daje „nieznane”).
    case subItemCount
    /// Warunek-skrypt: plik „przechodzi”, gdy skrypt kończy się kodem 0. Skrypty z warunków **nie są wykonywane w podglądzie i teście reguły**
    /// (tam warunek jest „nieznany”), bo nie wolno uruchamiać cudzego kodu przy samym oglądaniu.
    case passesShell, passesAppleScript, passesJavaScript
    /// Dowolny atrybut Spotlight (`kMDItem…`) wskazany kluczem w warunku.
    case other
    /// „Treść zawiera pole”: opis pola (np. „numer konta”) w wartości, nazwa pola w `key`. Pole wyodrębnia model **na urządzeniu**; warunek
    /// jest spełniony, gdy pole znaleziono, a jego wartość trafia do atrybutu `{field.<nazwa>}` i `customField`.
    case contentField
    /// Miejsce wykonania zdjęcia z EXIF GPS (do przenoszenia zdjęć „z okolic X”). Tylko obrazy z danymi GPS; porównanie liczone lokalnie.
    case gpsLocation
    /// Nazwa miejsca zdjęcia (miasto, region, kraj) z odwrotnego geokodowania. **Wysyła współrzędne do Apple**; działa tylko po włączeniu
    /// w Ustawieniach (domyślnie wyłączone).
    case gpsPlace
    /// Wartość pola wyodrębnionego warunkiem „treść zawiera pole” (nazwa w `key`) jako atrybut tekstowy.
    case customField

    /// Kolejność i grupy w menu atrybutów (jak w Hazelu: dane pliku, skrypty, „Inny…”).
    public static let menuGroups: [[FileAttribute]] = [
        [.name, .fileExtension, .fileName, .dateAdded, .dateCreated, .dateModified, .dateLastOpened, .dateTaken, .dateLastMatched, .currentTime, .kind,
         .tags, .colorLabel, .comment, .size, .isLocked, .contents, .sourceURL, .gpsLocation, .gpsPlace, .subfolderDepth, .subItemCount, .anyFile],
        [.passesAppleScript, .passesJavaScript, .passesShell],
        [.contentField, .customField],
        [.other],
    ]

    public var isDate: Bool {
        switch self {
        case .dateAdded, .dateCreated, .dateModified, .dateLastOpened, .dateTaken, .dateLastMatched: true
        default: false
        }
    }

    public var isText: Bool {
        switch self {
        case .name, .fileName, .fileExtension, .comment, .sourceURL, .contents, .customField, .gpsPlace: true
        default: false
        }
    }
}

/// Jednostka względnego okresu („w ciągu ostatnich 7 dni”). Miesiące i lata liczone kalendarzowo.
public enum RelativeUnit: String, CaseIterable, Sendable, Codable {
    case minute, hour, day, week, month, year

    /// Składnik kalendarza do przesuwania dat (tydzień to `weekOfYear`, a nie 7 × dzień po zmianie czasu).
    var calendarComponent: Calendar.Component {
        switch self {
        case .minute: .minute
        case .hour: .hour
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }
}

public struct RelativeDuration: Equatable, Hashable, Sendable, Codable {
    public static let amountLimits: ClosedRange<Int> = 1...100_000

    public var amount: Int
    public var unit: RelativeUnit

    public init(amount: Int, unit: RelativeUnit) {
        self.amount = amount
        self.unit = unit
    }

    public var problem: String? {
        Self.amountLimits.contains(amount) ? nil : L("Liczba w okresie względnym musi mieścić się w zakresie 1…100000.")
    }
}

/// Kolor etykiety Findera: 0 = brak, 1…7 jak w systemie (szary, zielony, fioletowy, niebieski, żółty, czerwony, pomarańczowy).
public struct ColorLabel: Equatable, Hashable, Sendable, Codable {
    public static let range: ClosedRange<Int> = 0...7
    public var number: Int
    public init(_ number: Int) { self.number = number }
    public var isValid: Bool { Self.range.contains(number) }
}
