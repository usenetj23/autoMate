import AutoMateCore
import AutoMateFiles
import SwiftUI

/// Lista atrybutów Spotlight z nazwą i opisem (jak „Select an attribute” w Hazelu), z wyszukiwarką.
struct SpotlightPickerView: View {
    let select: (SpotlightAttribute) -> Void
    let close: () -> Void
    @State private var all: [SpotlightAttribute] = []
    @State private var query = ""
    @State private var isLoading = true

    private var shown: [SpotlightAttribute] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.details.localizedCaseInsensitiveContains(q) || $0.key.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Wybierz atrybut").font(.title3.bold())
                Spacer()
                SearchField(prompt: L("Szukaj"), text: $query).frame(width: 240)
            }
            if isLoading {
                HStack { ProgressView(); Text("Wczytuję schemat Spotlight…") }
            } else {
                Table(shown) {
                    TableColumn("Nazwa") { item in Text(item.name).help(item.key) }
                    TableColumn("Opis") { item in Text(item.details).foregroundStyle(.secondary) }
                    TableColumn("Klucz") { item in Text(item.key).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary) }
                }
                .scrollContentBackground(.hidden)
                .contextMenu(forSelectionType: SpotlightAttribute.ID.self) { _ in } primaryAction: { ids in
                    if let id = ids.first, let item = all.first(where: { $0.id == id }) { select(item); close() }
                }
                Text("Kliknij dwukrotnie, żeby wybrać. Atrybut jest czytany z indeksu Spotlight: plik niezaindeksowany albo bez tego atrybutu nie pasuje do warunku.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack { Spacer(); Button("Anuluj", action: close) }
        }
        .padding(20)
        .frame(width: 760, height: 560)
        .themedSheet()
        .task {
            all = await Task.detached(priority: .userInitiated) { SpotlightCatalog.attributes() }.value
            isLoading = false
        }
    }
}
