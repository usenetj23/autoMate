import AutoMateCore
import SwiftUI

/// Opcjonalne polecenie dla Intermezzo (przerwy, pauza, czuwanie, barwa ekranu), wysyłane adresem `intermezzo://`.
struct IntermezzoSection: View {
    let editor: TriggerEditorModel
    let scope: ActionScope
    var compact = false

    private var isOn: Binding<Bool> {
        Binding(
            get: { editor.intermezzoCommand(scope) != nil },
            set: { editor.setIntermezzo($0 ? editor.defaultIntermezzoCommand : nil, scope: scope) })
    }

    private var entry: Binding<String> {
        Binding(
            get: { editor.intermezzoEntry(scope)?.path ?? IntermezzoCommand.entries[0].path },
            set: { editor.chooseIntermezzoEntry($0, scope: scope) })
    }

    private var time: Binding<String> {
        Binding(
            get: { editor.intermezzoTime(scope) },
            set: { editor.setIntermezzoTime($0, scope: scope) })
    }

    var body: some View {
        if compact { fields } else { Section("Intermezzo") { fields } }
    }

    @ViewBuilder private var fields: some View {
        Toggle(compact ? "Polecenie Intermezzo" : "Wyślij polecenie do Intermezzo", isOn: isOn)
            .infoTip(L("Gdy wyzwalacz zadziała, autoMate wyśle wybrane polecenie do aplikacji Intermezzo (przerwy, czuwanie, barwa ekranu). Intermezzo musi być zainstalowane."))
        if editor.intermezzoCommand(scope) != nil {
            Picker("Polecenie", selection: entry) {
                ForEach(IntermezzoCommand.entries, id: \.path) { Text($0.title).tag($0.path) }
            }
            .infoTip(L("Co ma zrobić Intermezzo. Jeśli w ustawieniach Intermezzo wyłączono sterowanie adresami dla danej grupy poleceń, polecenie zostanie zignorowane bez komunikatu."))
            if editor.intermezzoEntry(scope)?.takesTime == true {
                TextField("Czas", text: time, prompt: Text("np. 10m, 2h, 90s"))
                    .multilineTextAlignment(.trailing)
                    .infoTip(L("Na jak długo: liczba całkowita (do 4 cyfr) z jednostką s, m, h lub d, np. 90s, 10m, 2h, 1d."))
            }
            if !compact {
                Text("Działa, gdy Intermezzo jest zainstalowane; jeśli nie jest uruchomione, adres je uruchomi.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
