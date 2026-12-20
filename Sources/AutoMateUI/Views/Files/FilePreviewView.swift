import AutoMateFiles
import SwiftUI

struct FilePreviewView: View {
    let model: FilePreviewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(model.summary).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if model.isLoading { ProgressView().controlSize(.small) }
                Button("Odśwież") { Task { await model.refresh() } }
                if model.allowsRun {
                    Button("Uruchom teraz") { Task { await model.requestRun() } }
                        .disabled(!model.canRun)
                }
            }
            if let message = model.message { Text(message).font(.callout).foregroundStyle(.orange) }
            if model.rows.isEmpty, !model.isLoading {
                Text("Żaden plik w tym folderze nie pasuje do reguł.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.rows) { row in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(row.path).font(.system(.body, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Pill(text: row.status, tint: row.isProblem ? .red : (row.isChange ? .green : .secondary))
                    }
                    Text("\(row.rule): \(row.action)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
        .alert("Uruchomić reguły na prawdziwych plikach?", isPresented: Binding(get: { model.isConfirmingRun }, set: { if !$0 { model.cancelRun() } })) {
            Button("Uruchom", role: .destructive) { Task { await model.confirmRun() } }
            Button("Anuluj", role: .cancel) { model.cancelRun() }
        } message: {
            Text("Pliki w tym folderze zostaną przeniesione, zmienione albo przeniesione do Kosza zgodnie z regułami. Każdą akcję zapisujemy w historii, więc większość da się cofnąć.")
        }
    }
}
