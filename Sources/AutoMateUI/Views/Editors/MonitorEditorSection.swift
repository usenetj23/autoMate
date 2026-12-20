import SwiftUI

/// Monitory: podłączone teraz i zaznaczone wcześniej. Bez zaznaczenia wyzwalacz reaguje na każdy.
struct MonitorEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        Section("Monitory") {
            let rows = editor.monitorRows
            if rows.isEmpty {
                Text("Brak podłączonych monitorów.").foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                ChoiceToggle(
                    isOn: row.isSelected, toggle: { editor.toggleMonitor(row.ref) }, title: row.ref.name,
                    isMissing: false
                ) {
                    Text(editor.isMonitorConnected(row.ref) ? "podłączony teraz" : "odłączony")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("Bez zaznaczenia: dowolny monitor.").font(.callout).foregroundStyle(.secondary)
        }
    }
}
