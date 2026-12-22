import AutoMateCore
import AutoMateTriggers
import SwiftUI

/// Listy Przypomnień i pora dla przypomnień z samą datą.
struct ReminderEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        if editor.deniedPermission == .reminders {
            Section { PermissionNotice(permission: .reminders) }
        } else if let error = editor.loadError[.choices] {
            Section { Text(error).foregroundStyle(.red) }
        }
        ChoiceListSection(
            editor: editor, title: L("Listy przypomnień"), emptyText: L("Brak list przypomnień."),
            anyHint: L("Bez zaznaczenia: dowolna lista."),
            detail: { row in editor.isChoiceAvailable(row.ref) ? nil : L("niedostępna") })
        Section {
            DatePicker("Pora dla przypomnień bez godziny", selection: $editor.reminderDayTime, displayedComponents: .hourAndMinute)
                .infoTip(L("Przypomnienie z samą datą nie ma godziny, więc „Nadszedł termin” odpala tego dnia o tej porze. Przypomnienia z godziną jej nie używają."))
        }
    }
}
