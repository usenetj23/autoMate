import AutoMateCore
import SwiftUI

/// Ikona „i” przy opcji: najechanie pokazuje podpowiedź systemową, kliknięcie (także z klawiatury i VoiceOver) dymek z tym samym
/// tekstem. Tekst mówi, co opcja robi i jak ją ustawić; klucz tłumaczenia to polski napis (jak w `L`).
struct InfoTip: View {
    let text: String
    @State private var isShown = false

    init(_ text: String) { self.text = text }

    var body: some View {
        Button { isShown.toggle() } label: {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
                .imageScale(.medium)
        }
        .buttonStyle(.plain)
        .help(text)
        .accessibilityLabel(L("Opis opcji"))
        .accessibilityHint(text)
        .popover(isPresented: $isShown, arrowEdge: .trailing) {
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 300, alignment: .leading)
                .padding(12)
        }
    }
}

extension View {
    /// Dokłada ikonę „i” z opisem po prawej stronie kontrolki (wiersz formularza zostaje jednym wierszem).
    /// Tekst podawaj przez `L("…")`, żeby trafił do tłumaczeń.
    func infoTip(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            self
            InfoTip(text)
        }
    }
}
