import AutoMateCore
import SwiftUI

/// Ekran „Dodaj”: kafelki wszystkich typów; jeszcze nieobsługiwane wyszarzone.
struct AddTriggerView: View {
    let onSelect: (String) -> Void

    private let columns = [GridItem(.adaptive(minimum: 210, maximum: 320), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Dodaj wyzwalacz").font(.title2.weight(.semibold))
                    Text("Wybierz, na co autoMate ma reagować. Typu nie da się później zmienić.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                grid(TriggerKindInfo.all.filter(\.isAvailable))
                Text("Wkrótce").font(.headline).foregroundStyle(.secondary).padding(.top, 8)
                grid(TriggerKindInfo.all.filter { !$0.isAvailable })
            }
            .padding(20)
        }
    }

    private func grid(_ kinds: [TriggerKindInfo]) -> some View {
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(kinds) { info in
                KindTile(info: info) { onSelect(info.id) }
            }
        }
    }
}

private struct KindTile: View {
    let info: TriggerKindInfo
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: info.symbol)
                        .font(.title2)
                        .foregroundStyle(info.isAvailable ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .frame(height: 26)
                    Spacer()
                    if !info.isAvailable { Pill(text: L("wkrótce")) }
                }
                Text(info.title).font(.headline)
                Text(info.example)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2, reservesSpace: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedSurface(highlighted: isHovered && info.isAvailable)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!info.isAvailable)
        .opacity(info.isAvailable ? 1 : 0.6)
        .onHover { isHovered = $0 }
    }
}
