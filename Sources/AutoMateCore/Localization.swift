import Foundation

/// Tekst w języku interfejsu. Kluczem jest polski tekst z kodu; tłumaczenia są w
/// `Support/en.lproj`, a `Support/strings.py` sprawdza, czy są kompletne. Poza pakietem (testy, `swift run`) zostaje polski tekst.
public func L(_ text: String.LocalizationValue) -> String {
    String(localized: text, bundle: .main)
}
