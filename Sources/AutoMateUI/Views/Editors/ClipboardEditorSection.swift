import AutoMateCore
import AutoMateTriggers
import SwiftUI

/// Przekazywanie treści i aplikacje, z których kopie są pomijane.
struct ClipboardEditorSection: View {
    @Bindable var editor: TriggerEditorModel
    @State private var query = ""

    var body: some View {
        Section("Schowek") {
            Toggle("Przekazuj skopiowaną treść", isOn: $editor.clipboardIncludesText)
                .infoTip(L("Włączone: szczegółem jest skopiowany tekst, adres albo ścieżki plików. Wyłączone: tylko rodzaj danych (text, link, image, file, other), a autoMate nie czyta treści. macOS może zapytać o zgodę na odczyt schowka."))
            Text("Kopie oznaczone przez menedżer haseł jako poufne są zawsze pomijane. Nie każdy program je oznacza (np. rozszerzenia przeglądarek), więc swój menedżer haseł zaznacz też poniżej.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Pomijaj kopie z aplikacji") {
            SearchField(prompt: L("Szukaj aplikacji"), text: $query)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(editor.ignoredAppRows(query: query)) { row in
                        ChoiceToggle(isOn: row.isSelected, toggle: { editor.toggleIgnoredApp(row.ref) }, title: row.ref.name) {
                            Text(row.ref.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
            }
            .frame(height: 160)
            Text("Liczy się aplikacja na wierzchu w chwili wykrycia kopii.").font(.callout).foregroundStyle(.secondary)
        }
    }
}
