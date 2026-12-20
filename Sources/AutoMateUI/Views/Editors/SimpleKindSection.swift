import SwiftUI

/// Rodzaje bez parametrów (uśpienie, blokada, sesja, klapa, wygląd): formularz nie ma co wybierać, a opis jest już
/// w nagłówku, więc zostaje najwyżej brak zgody.
struct SimpleKindSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        if editor.deniedPermission == .focus {
            Section { PermissionNotice(permission: .focus) }
        }
    }
}
