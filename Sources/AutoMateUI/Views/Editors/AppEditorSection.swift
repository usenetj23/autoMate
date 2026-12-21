import AutoMateCore
import SwiftUI

/// Aplikacje z listy zainstalowanych i uruchomionych, opóźnienie akcji.
struct AppEditorSection: View {
    let editor: TriggerEditorModel
    @State private var query = ""

    var body: some View {
        Section("Aplikacje") {
            SearchField(prompt: L("Szukaj aplikacji"), text: $query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(editor.appRows(query: query)) { row in
                        ChoiceToggle(
                            isOn: row.isSelected, toggle: { editor.toggleApp(row.ref) }, title: row.ref.name,
                            isMissing: row.isMissing
                        ) {
                            Text(row.ref.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            .frame(height: 200)
            NumericTextField(editor: editor, field: .appDelay)
                .infoTip(L("Ile sekund odczekać po zdarzeniu aplikacji (uruchomienie, zamknięcie, aktywacja) przed uruchomieniem akcji. 0 oznacza bez czekania; zapis wyzwalacza anuluje oczekujące uruchomienia."))
        }
    }
}
