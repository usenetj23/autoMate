import AutoMateCore
import AutoMateActions
import SwiftUI

/// Wybór skrótu z listy systemowej: wyszukiwarka i „Odśwież listę”.
struct ShortcutPicker: View {
    let editor: TriggerEditorModel
    let scope: ActionScope
    var title = L("Skrót")
    @State private var isOpen = false
    @State private var query = ""

    private var currentName: String? { editor.action(scope)?.shortcut?.name }

    var body: some View {
        LabeledContent(title) {
            Button(currentName ?? L("Wybierz skrót…")) { isOpen = true }
                .popover(isPresented: $isOpen, arrowEdge: .bottom) { popover }
        }
        .infoTip(L("Skrót z aplikacji Skróty, który zostanie uruchomiony, gdy wyzwalacz zadziała. Kliknij i wybierz z listy (można szukać po nazwie); nowy skrót pojawi się po „Odśwież listę”."))
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 8) {
            SearchField(prompt: L("Szukaj skrótu"), text: $query)
            if let error = editor.loadError[.shortcuts] {
                Text(error).font(.caption).foregroundStyle(.red)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    row(L("Bez skrótu"), isCurrent: currentName == nil, italic: true) { select(nil) }
                    ForEach(TriggerEditorModel.filteredShortcuts(editor.shortcuts, query: query), id: \.self) { shortcut in
                        row(shortcut.name, isCurrent: shortcut.name == currentName) { select(shortcut) }
                    }
                }
            }
            .frame(height: 240)
            Divider()
            Button("Odśwież listę") { Task { await editor.refreshShortcuts() } }
        }
        .padding(12)
        .frame(width: 320)
    }

    private func row(_ text: String, isCurrent: Bool, italic: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(text).italic(italic).lineLimit(1)
                Spacer()
                if isCurrent { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .padding(.vertical, 4)
            .padding(.horizontal, 6)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private func select(_ shortcut: ShortcutInfo?) {
        editor.setShortcut(shortcut, scope: scope)
        isOpen = false
    }
}
