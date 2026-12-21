import AutoMateCore
import SwiftUI

/// Język interfejsu. macOS czyta go raz, przy starcie programu.
enum AppLanguage: String, CaseIterable {
    case system, english = "en", polish = "pl"

    private static let defaultsKey = "AppleLanguages"

    /// Wybór zapisany w ustawieniach samego programu; bez niego obowiązuje język systemu.
    static func current(domain: [String: Any]?) -> AppLanguage {
        guard let first = (domain?[defaultsKey] as? [String])?.first else { return .system }
        return allCases.first { $0 != .system && first.hasPrefix($0.rawValue) } ?? .system
    }

    static var current: AppLanguage {
        current(domain: Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) })
    }

    func apply(to defaults: UserDefaults = .standard) {
        if self == .system { defaults.removeObject(forKey: Self.defaultsKey) } else { defaults.set([rawValue], forKey: Self.defaultsKey) }
    }
}

/// Napisy wyboru są dwujęzyczne, żeby dało się go odnaleźć w każdym języku.
struct LanguageSection: View {
    let restart: (@MainActor () -> Void)?
    @State private var choice = AppLanguage.current
    @State private var changed = false

    var body: some View {
        Section {
            Picker(selection: $choice) {
                Text(verbatim: "Systemowy / System").tag(AppLanguage.system)
                Text(verbatim: "English").tag(AppLanguage.english)
                Text(verbatim: "Polski").tag(AppLanguage.polish)
            } label: { Text(verbatim: "Język / Language") }
            .infoTip(L("Język okien i komunikatów autoMate. Systemowy: według języka ustawionego w macOS. Zmiana działa po ponownym uruchomieniu programu."))
            .onChange(of: choice) { _, new in
                new.apply()
                changed = true
            }
            if changed {
                LabeledContent {
                    if let restart {
                        Button(action: restart) { Text(verbatim: "Uruchom ponownie / Restart") }
                    }
                } label: { Text(verbatim: "Zmiana działa po ponownym uruchomieniu. / Applies after a restart.") }
            }
        }
    }
}
