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
            if editor.selectedChoices.isEmpty && !editor.messageAnySender {
                Text("Nie wybrano nadawców: wyzwalacz nic nie uruchomi.").foregroundStyle(.orange)
            }
            ForEach(editor.selectedChoices, id: \.id) { ref in
                HStack {
                    Text(ref.name)
                    Spacer()
                    Button { editor.removeMessageSender(ref.id) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                }
            }
            HStack {
                TextField("Numer telefonu (+48…) lub e-mail", text: $sender)
                Button("Dodaj") { editor.addMessageSender(sender); sender = "" }
                    .disabled(sender.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                TextField("Albo fragment identyfikatora", text: $fragment)
                Button("Dodaj") { editor.addNamePattern(fragment); fragment = "" }
                    .disabled(fragment.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Toggle("Każdy nadawca", isOn: $editor.messageAnySender)
            Text(editor.messageAnySender
                 ? "Treść każdej wiadomości, także od nieznanych numerów i kodów weryfikacyjnych, trafi do akcji (np. do czytania na głos)."
                 : "Numer można wpisać z odstępami albo bez kierunkowego. Nazwy kontaktów nie są dostępne: autoMate widzi tylko numer lub e-mail nadawcy.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Treść") {
            Toggle("Tylko wiadomości o określonej treści", isOn: $editor.messageTextFilterEnabled)
            if editor.messageTextFilterEnabled {
                Picker("Treść", selection: $editor.messageTextPattern.mode) {
                    ForEach(TextPattern.Mode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Wzorzec", text: $editor.messageTextPattern.value)
            }
        }
    }
}
