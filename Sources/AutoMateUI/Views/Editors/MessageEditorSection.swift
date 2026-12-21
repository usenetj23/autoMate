import AutoMateCore
import AutoMateTriggers
import SwiftUI

/// Wyzwalacz „Wiadomość”: nadawcy (wpisywani ręcznie, bo Kontakty wymagałyby osobnej zgody), „każdy nadawca” i filtr treści.
struct MessageEditorSection: View {
    @Bindable var editor: TriggerEditorModel
    @State private var sender = ""
    @State private var fragment = ""

    var body: some View {
        if editor.deniedPermission == .fullDiskAccess {
            Section { PermissionNotice(permission: .fullDiskAccess) }
        }
        Section("Nadawcy") {
            Toggle("Każdy nadawca", isOn: $editor.messageAnySender)
                .infoTip(L("Wyzwalacz reaguje na wiadomości od wszystkich. Lista nadawców jest wtedy ukryta i pomijana, ale zostaje zapisana: wyłącz przełącznik, żeby do niej wrócić. Filtr treści poniżej nadal działa."))
            // Przy „każdym nadawcy” lista jest pomijana (`MessageSpec.matches`), więc jej nie pokazujemy; zostaje zapisana na powrót.
            if !editor.messageAnySender {
                if editor.selectedChoices.isEmpty {
                    Text("Nie wybrano nadawców: wyzwalacz nic nie uruchomi.").foregroundStyle(.orange)
                }
                ForEach(editor.selectedChoices, id: \.id) { ref in
                    HStack {
                        Text(ref.name)
                        Spacer()
                        Button { editor.removeMessageSender(ref.id) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                            .help("Usuń nadawcę").accessibilityLabel("Usuń nadawcę")
                    }
                }
                HStack {
                    TextField("Numer telefonu (+48…) lub e-mail", text: $sender)
                        .infoTip(L("Numer telefonu lub e-mail nadawcy, np. +48 600 100 200. Wpisz i kliknij „Dodaj”; można dodać kilku nadawców."))
                    Button("Dodaj") { editor.addMessageSender(sender); sender = "" }
                        .disabled(sender.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                HStack {
                    TextField("Albo fragment identyfikatora", text: $fragment)
                        .infoTip(L("Część numeru lub adresu, np. „@firma.pl”: pasuje każdy nadawca, którego numer albo e-mail ją zawiera. Wpisz i kliknij „Dodaj”."))
                    Button("Dodaj") { editor.addNamePattern(fragment); fragment = "" }
                        .disabled(fragment.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Text(editor.messageAnySender
                 ? "Treść każdej wiadomości, także od nieznanych numerów i kodów weryfikacyjnych, trafi do akcji (np. do czytania na głos)."
                 : "Numer można wpisać z odstępami albo bez kierunkowego. Nazwy kontaktów nie są dostępne: autoMate widzi tylko numer lub e-mail nadawcy.")
                .font(.callout).foregroundStyle(.secondary)
            Label("Numer nadawcy SMS da się podrobić: nie dawaj temu wyzwalaczowi akcji, które otwierają dostęp, kasują pliki albo wysyłają dane.", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        }
        Section("Treść") {
            Toggle("Tylko wiadomości o określonej treści", isOn: $editor.messageTextFilterEnabled)
                .infoTip(L("Gdy włączone, liczą się tylko wiadomości, których treść pasuje do wzorca. Wyłączone: każda wiadomość od wybranych nadawców."))
            if editor.messageTextFilterEnabled {
                Picker("Treść", selection: $editor.messageTextPattern.mode) {
                    ForEach(TextPattern.Mode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .infoTip(L("Jak porównać tekst z wzorcem: zawiera, zaczyna się od, jest równy albo wyrażenie regularne (regex). Wielkość liter nie ma znaczenia."))
                TextField("Wzorzec", text: $editor.messageTextPattern.value)
                    .infoTip(L("Tekst szukany w treści wiadomości, np. „kod”. Pole nie może być puste."))
            }
        }
    }
}
