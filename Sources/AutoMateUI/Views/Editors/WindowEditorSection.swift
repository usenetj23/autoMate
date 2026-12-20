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
            Picker("Tytuł", selection: $editor.windowPattern.mode) {
                ForEach(TextPattern.Mode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            TextField("Wzorzec", text: $editor.windowPattern.value)
        }
    }
}
