import AutoMateFiles
import SwiftUI

/// Arkusz „Testuj regułę”: co zrobiłaby ta jedna reguła na plikach folderu (nic nie jest zmieniane).
struct RuleTestView: View {
    let model: FilePreviewModel
    let ruleName: String
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Test reguły „\(ruleName)”").font(.title3.bold())
            Text("Podgląd ocenia tylko tę regułę na plikach folderu, niezależnie od reguł wyżej i od tego, czy jest włączona. Niczego nie zmienia.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView { FilePreviewView(model: model) }
            HStack { Spacer(); Button("Zamknij", action: close).buttonStyle(.themedPrimary) }
        }
        .padding(20)
        .frame(width: 620, height: 520)
        .themedSheet()
        .task { await model.refresh() }
    }
}
