import AutoMateSources
import SwiftUI

/// VPN-y z listy systemowej, z typem i bieżącym stanem.
struct VPNEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        Section("VPN-y wykryte w systemie") {
            if let error = editor.loadError[.vpn] {
                Text(error).foregroundStyle(.red)
            }
            let rows = editor.vpnRows
            if rows.isEmpty, editor.loadError[.vpn] == nil {
                Text("Brak usług VPN w Ustawieniach systemowych.").foregroundStyle(.secondary)
            }
            ForEach(rows, id: \.row.id) { item in
                ChoiceToggle(
                    isOn: item.row.isSelected, toggle: { editor.toggleVPN(item.row.ref) }, title: item.row.ref.name,
                    isMissing: item.row.isMissing
                ) {
                    if let kind = item.kind { Pill(text: kind) }
                    if let state = item.state {
                        Pill(text: state.label, tint: state == .connected ? .green : .secondary)
                    }
                }
            }
        }
    }
}
