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
            .infoTip(L("Gdy wyzwalacz zadziała, autoMate wyda wybrane polecenie zaporze eNGF (musi być w folderze Aplikacje). Poza włączeniem blokady ruchu eNGF musi na to zezwalać w swoich ustawieniach (Prywatność i dane, dostęp dla engfctl). Od eNGF 0.6 polecenie, które osłabia ochronę, czeka na Twoją zgodę w oknie eNGF."))
        if let command = editor.engfCommand(scope) {
            Picker("Polecenie", selection: entry) {
                ForEach(EngfCommand.entries, id: \.path) { Text($0.title).tag($0.path) }
            }
            .infoTip(L("Co ma zrobić eNGF: włączyć lub wyłączyć blokadę ruchu (Lockdown), wznowić ochronę, przełączyć tryb (pytaj albo odmawiaj) lub profil. Poleceń wyłączających ochronę celowo nie ma na liście."))
            if EngfCommand.entry(for: command)?.takesProfile == true {
                TextField("Nazwa profilu", text: profile).multilineTextAlignment(.trailing)
                    .infoTip(L("Nazwa profilu dokładnie tak, jak w eNGF (do 100 znaków, nie może zaczynać się od „-”)."))
            }
            if !compact {
                Text("Wymaga w eNGF: Ustawienia, Prywatność i dane, dostęp dla engfctl razem z prawem do zmian. Samo włączenie blokady ruchu tego prawa nie potrzebuje. Wyłączenie blokady, zmiana profilu i łagodniejszy tryb czekają na zgodę w oknie eNGF, najwyżej minutę.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
