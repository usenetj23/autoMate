import AutoMateCore
import SwiftUI

/// Opcjonalne polecenie dla eNGF (blokada ruchu, tryb, profil), wykonywane jego programem `engfctl`.
struct EngfSection: View {
    let editor: TriggerEditorModel
    let scope: ActionScope
    var compact = false

    private var isOn: Binding<Bool> {
        Binding(
            get: { editor.engfCommand(scope) != nil },
            set: { editor.setEngf($0 ? EngfCommand.entries[0].path : nil, scope: scope) })
    }

    private var entry: Binding<String> {
        Binding(
            get: { editor.engfCommand(scope).flatMap(EngfCommand.entry(for:))?.path ?? EngfCommand.entries[0].path },
            set: { editor.setEngf($0, scope: scope) })
    }

    private var profile: Binding<String> {
        Binding(
            get: { String((editor.engfCommand(scope) ?? "").dropFirst(EngfCommand.profilePrefix.count)) },
            set: { editor.setEngf(EngfCommand.profilePrefix + $0, scope: scope) })
    }

    var body: some View {
        if compact { fields } else { Section("eNGF") { fields } }
    }

    @ViewBuilder private var fields: some View {
        Toggle(compact ? "Polecenie eNGF" : "Wyślij polecenie do eNGF", isOn: isOn)
        if let command = editor.engfCommand(scope) {
            Picker("Polecenie", selection: entry) {
                ForEach(EngfCommand.entries, id: \.path) { Text($0.title).tag($0.path) }
            }
            if EngfCommand.entry(for: command)?.takesProfile == true {
                TextField("Nazwa profilu", text: profile).multilineTextAlignment(.trailing)
            }
            if !compact {
                Text("Wymaga w eNGF: Ustawienia, Data, dostęp dla engfctl razem z prawem do zmian. Samo włączenie blokady ruchu tego prawa nie potrzebuje.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
