import SwiftUI

/// Sparowane urządzenia Bluetooth. Nazwy się powtarzają, więc widać też adres.
struct BluetoothEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        if editor.deniedPermission == .bluetooth {
            Section { PermissionNotice(permission: .bluetooth) }
        }
        Section("Urządzenia sparowane") {
            let rows = editor.deviceRows
            if rows.isEmpty {
                Text("Brak sparowanych urządzeń.").foregroundStyle(.secondary)
            }
            ForEach(rows) { row in
                ChoiceToggle(
                    isOn: row.isSelected, toggle: { editor.toggleDevice(row.ref) }, title: row.ref.name,
                    isMissing: row.isMissing
                ) {
                    Text(row.ref.id).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}
