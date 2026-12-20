import AutoMateCore
import Foundation

/// Atrybuty jednego pliku odczytane w jednym przebiegu. Ewaluator warunków pracuje na tym zdjęciu, a nie na systemie plików,
/// więc jest testowalny na atrapach, a wszystkie warunki jednej reguły widzą ten sam stan pliku.
public struct FileSnapshot: Equatable, Sendable {
    public var path: String
    /// Nazwa bez rozszerzenia.
    public var name: String
    /// Nazwa z rozszerzeniem.
    public var fileName: String
    /// Rozszerzenie bez kropki, w oryginalnej wielkości liter (porównania są bez rozróżniania wielkości).
    public var fileExtension: String
    public var isDirectory: Bool
    /// Pakiet (`.app`, biblioteka): traktowany jako jeden element.
    public var isPackage: Bool
    public var isSymbolicLink: Bool
    /// Identyfikator typu (`public.png`) i wszystkie typy nadrzędne (`public.image`, `public.data`, …); `conformsTo` sprawdza członkostwo.
    public var contentTypes: Set<String>
    /// Opis rodzaju w języku systemu („Obraz PNG”); do porównań „rodzaj równa się”.
    public var kindDescription: String?
    /// Rozmiar pliku w bajtach; `nil` dla folderów (rozmiar zawartości liczy się osobno) i gdy nieznany.
    public var size: Int64?
    public var dateAdded: Date?
    public var dateCreated: Date?
    public var dateModified: Date?
    public var dateLastOpened: Date?
    /// Data zrobienia zdjęcia (EXIF ze strefą); `nil` poza obrazami z danymi EXIF.
    public var dateTaken: Date?
    /// Miejsce wykonania zdjęcia (EXIF GPS); `nil` poza obrazami z danymi GPS.
    public var gps: GPSCoordinate?
    /// Nazwa miejsca zdjęcia; ustawiana tylko, gdy reguła jej potrzebuje i odwrotne geokodowanie jest włączone. `placeAttempted`: usługa odpowiedziała
    /// (także „nic tu nie ma”); bez tego nazwa jest „nieznana”.
    public var place: PlaceName?
    public var placeAttempted = false
    public var tags: [String]
    /// Kolor etykiety Findera: 0 = brak.
    public var colorLabel: Int
    public var comment: String?
    public var isLocked: Bool
    /// Adresy, z których plik pobrano (`kMDItemWhereFroms`), od najbardziej szczegółowego.
    public var sourceURLs: [String]
    /// Treść pliku (zob. `FileAttribute.contents`); `nil` = nieznana (nie odczytywano albo się nie udało).
    public var contents: String?
    /// Głębokość względem obserwowanego folderu (0 = bezpośrednio w nim); ustawia przetwarzanie. `nil` = nieznana.
    public var subfolderDepth: Int?
    /// Liczba elementów folderu (bez śmieci systemowych); `nil` dla zwykłych plików.
    public var itemCount: Int?
    /// Pola wyodrębnione z treści (nazwa → wartość) i nazwy pól, o które model **już zapytano** (także te bez wyniku).
    public var fields: [String: String] = [:]
    public var fieldsAttempted: Set<String> = []

    public init(
        path: String, name: String? = nil, fileName: String? = nil, fileExtension: String? = nil,
        isDirectory: Bool = false, isPackage: Bool = false, isSymbolicLink: Bool = false, contentTypes: Set<String> = [],
        kindDescription: String? = nil, size: Int64? = nil, dateAdded: Date? = nil, dateCreated: Date? = nil,
        dateModified: Date? = nil, dateLastOpened: Date? = nil, tags: [String] = [], colorLabel: Int = 0, comment: String? = nil,
        isLocked: Bool = false, sourceURLs: [String] = []
    ) {
        let url = URL(fileURLWithPath: path)
        self.path = path
        self.fileName = fileName ?? url.lastPathComponent
        self.fileExtension = fileExtension ?? url.pathExtension
        self.name = name ?? (self.fileExtension.isEmpty ? self.fileName : String(self.fileName.dropLast(self.fileExtension.count + 1)))
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isSymbolicLink = isSymbolicLink
        self.contentTypes = contentTypes
        self.kindDescription = kindDescription
        self.size = size
        self.dateAdded = dateAdded
        self.dateCreated = dateCreated
        self.dateModified = dateModified
        self.dateLastOpened = dateLastOpened
        self.tags = tags
        self.colorLabel = colorLabel
        self.comment = comment
        self.isLocked = isLocked
        self.sourceURLs = sourceURLs
    }
}

public enum FileAttributeError: Error, Equatable, Sendable, CustomStringConvertible {
    case notFound(String)
    case unreadable(String, String)

    public var description: String {
        switch self {
        case .notFound(let path): L("Nie ma pliku: \(path)")
        case .unreadable(let path, let reason): L("Nie można odczytać atrybutów \(path): \(reason)")
        }
    }
}

/// Granica z systemem plików: odczyt atrybutów jednego pliku. Produkcyjnie `SystemFileAttributes`, w testach atrapa.
public protocol FileAttributeReading: Sendable {
    func read(path: String) throws -> FileSnapshot
}

public struct GPSCoordinate: Equatable, Sendable, Codable {
    public var latitude: Double
    public var longitude: Double
    public init(latitude: Double, longitude: Double) { self.latitude = latitude; self.longitude = longitude }

    /// Odległość po powierzchni Ziemi w metrach (wzór haversine; błąd rzędu 0,5 % jest bez znaczenia dla promieni od setek metrów).
    public func distance(to other: GPSCoordinate) -> Double {
        let r = 6_371_008.8
        let p1 = latitude * .pi / 180, p2 = other.latitude * .pi / 180
        let dp = p2 - p1, dl = (other.longitude - longitude) * .pi / 180
        let a = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * r * asin(min(1, sqrt(a)))
    }
}
