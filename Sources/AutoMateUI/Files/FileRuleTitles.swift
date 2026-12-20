import AutoMateCore
import AutoMateFiles
import Foundation

/// Polskie nazwy dla edytora reguł plikowych (widoki nie mają logiki, a każdy przypadek enuma musi mieć nazwę: patrz test).
public enum FileRuleTitles {
    public static func attribute(_ attribute: FileAttribute) -> String {
        switch attribute {
        case .name: L("Nazwa (bez rozszerzenia)")
        case .fileName: L("Nazwa z rozszerzeniem")
        case .fileExtension: L("Rozszerzenie")
        case .kind: L("Rodzaj (UTI)")
        case .size: L("Rozmiar")
        case .dateAdded: L("Data dodania")
        case .dateCreated: L("Data utworzenia")
        case .dateModified: L("Data modyfikacji")
        case .dateLastOpened: L("Data ostatniego otwarcia")
        case .dateLastMatched: L("Data ostatniego dopasowania")
        case .tags: L("Tagi")
        case .colorLabel: L("Kolor etykiety")
        case .comment: L("Komentarz Findera")
        case .contents: L("Treść pliku (tekst, PDF, OCR)")
        case .isLocked: L("Zablokowany")
        case .sourceURL: L("Adres pobrania")
        case .anyFile: L("Każdy plik")
        case .currentTime: L("Bieżąca godzina")
        case .subfolderDepth: L("Głębokość podfolderu")
        case .subItemCount: L("Liczba elementów w folderze")
        case .passesShell: L("Przechodzi skrypt powłoki")
        case .passesAppleScript: L("Przechodzi AppleScript")
        case .passesJavaScript: L("Przechodzi JavaScript")
        case .other: L("Inny atrybut Spotlight…")
        case .dateTaken: L("Data zrobienia zdjęcia (EXIF)")
        case .gpsLocation: L("Miejsce zrobienia zdjęcia (EXIF GPS)")
        case .gpsPlace: L("Nazwa miejsca zdjęcia (miasto, region, kraj)")
        case .contentField: L("Treść zawiera pole (AI na urządzeniu)")
        case .customField: L("Pole z treści (własny atrybut)")
        }
    }

    public static func op(_ op: ConditionOperator) -> String {
        switch op {
        case .equals: L("jest równe")
        case .contains: L("zawiera")
        case .beginsWith: L("zaczyna się od")
        case .endsWith: L("kończy się na")
        case .matchesRegex: L("pasuje do wyrażenia regularnego")
        case .greaterThan: L("jest większe niż")
        case .lessThan: L("jest mniejsze niż")
        case .inLast: L("w ciągu ostatnich")
        case .isToday: L("jest dzisiaj")
        case .isAfterLastMatched: L("jest późniejsza niż ostatnie dopasowanie")
        case .isBefore: L("jest przed")
        case .isAfter: L("jest po")
        case .conformsTo: L("jest typu")
        case .isEmpty: L("jest puste")
        case .isTrue: L("jest włączone")
        case .containsField: L("zawiera pole opisane jako")
        case .withinRadius: L("leży w promieniu od punktu")
        }
    }

    public static func unit(_ unit: RelativeUnit) -> String {
        switch unit {
        case .minute: L("minut")
        case .hour: L("godzin")
        case .day: L("dni")
        case .week: L("tygodni")
        case .month: L("miesięcy")
        case .year: L("lat")
        }
    }

    public static func group(_ mode: GroupMode) -> String {
        switch mode {
        case .all: L("wszystkie z poniższych")
        case .any: L("którykolwiek z poniższych")
        case .none: L("żaden z poniższych")
        }
    }

    public static func colorLabel(_ number: Int) -> String {
        [L("Brak"), L("Szary"), L("Zielony"), L("Fioletowy"), L("Niebieski"), L("Żółty"), L("Czerwony"), L("Pomarańczowy")][min(max(number, 0), 7)]
    }

    public static func conflict(_ policy: ConflictPolicy) -> String {
        switch policy {
        case .number: L("dopisz numer (jak Finder)")
        case .skip: L("pomiń akcję")
        case .replace: L("zastąp istniejący plik (stary do Kosza)")
        case .throwAway: L("wyrzuć nowy plik (do Kosza)")
        }
    }

    public static func language(_ language: ScriptLanguage) -> String {
        switch language {
        case .shell: L("Powłoka")
        case .appleScript: "AppleScript"
        case .javaScript: "JavaScript (JXA)"
        }
    }
}
