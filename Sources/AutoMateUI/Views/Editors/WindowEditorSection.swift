import AutoMateCore
import AutoMateTriggers
import SwiftUI

/// Wzorzec tytułu okna, opcjonalnie tylko dla jednej aplikacji.
struct WindowEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        if editor.deniedPermission == .accessibility {
            Section { PermissionNotice(permission: .accessibility) }
        }
        Section("Okno") {
            Picker("Aplikacja", selection: $editor.windowAppID) {
                Text("Dowolna").tag(String?.none)
                ForEach(editor.apps, id: \.id) { Text($0.name).tag(Optional($0.id)) }
            }
            .infoTip(L("Okno musi należeć do tej aplikacji, a aplikacja musi być na wierzchu. „Dowolna” sprawdza aktywne okno każdej aplikacji."))
            Picker("Tytuł", selection: $editor.windowPattern.mode) {
                ForEach(TextPattern.Mode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .infoTip(L("Jak porównać tekst z wzorcem: zawiera, zaczyna się od, jest równy albo wyrażenie regularne (regex). Wielkość liter nie ma znaczenia."))
            TextField("Wzorzec", text: $editor.windowPattern.value)
                .infoTip(L("Tekst szukany w tytule aktywnego okna, np. „Zoom Meeting”. „Pasuje” przychodzi, gdy tytuł zaczyna pasować, a „Przestał pasować”, gdy przestaje."))
        }
    }
}
