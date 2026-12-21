import Foundation

/// Tekst w języku interfejsu. Kluczem jest polski tekst z kodu; tłumaczenia są w
/// `Support/en.lproj`, a `Support/strings.py` sprawdza, czy są kompletne. Poza pakietem (testy, `swift run`) zostaje polski tekst.
public func L(_ text: String.LocalizationValue) -> String {
    String(localized: text, bundle: .main)
}

/// Locale języka interfejsu (dni tygodnia, miesiące): w pakiecie .app ten, który wybrał system albo użytkownik dla aplikacji;
/// poza pakietem polski, jak teksty `L`.
public var interfaceLocale: Locale {
    guard Bundle.main.bundleURL.pathExtension == "app", let language = Bundle.main.preferredLocalizations.first else {
        return Locale(identifier: "pl_PL")
    }
    return Locale(identifier: language)
}
