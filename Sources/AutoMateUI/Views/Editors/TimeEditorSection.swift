import AutoMateCore
import AutoMateSources
import SwiftUI

/// Harmonogram: jednostka, pora, dni tygodnia, przedział „między” i „nie pomijaj”.
struct TimeEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    private static let weekdayNames = [L("Pn"), L("Wt"), L("Śr"), L("Cz"), L("Pt"), L("So"), L("Nd")]

    var body: some View {
        Section("Harmonogram") {
            Picker("Powtarzaj", selection: $editor.timeUnit) {
                Text("Co kilka minut").tag(TimeSchedule.Unit.minutes)
                Text("Co kilka godzin").tag(TimeSchedule.Unit.hours)
                Text("Codziennie").tag(TimeSchedule.Unit.daily)
                Text("Co tydzień").tag(TimeSchedule.Unit.weekly)
            }
            switch editor.timeUnit {
            case .minutes:
                NumericTextField(editor: editor, field: .timeEvery, prompt: "1…1440")
            case .hours:
                NumericTextField(editor: editor, field: .timeEvery, prompt: "1…24")
                NumericTextField(editor: editor, field: .timeMinute, prompt: "0…59")
            case .daily, .weekly:
                DatePicker("Godzina", selection: $editor.timeOfDay, displayedComponents: .hourAndMinute)
            }
            HStack {
                Text("Dni tygodnia")
                Spacer()
                ForEach(1...7, id: \.self) { day in
                    Toggle(Self.weekdayNames[day - 1], isOn: Binding(
                        get: { editor.isWeekdaySelected(day) }, set: { _ in editor.toggleWeekday(day) }))
                        .toggleStyle(.button)
                }
            }
            Toggle("Tylko w przedziale godzin", isOn: $editor.hasBetween)
            if editor.hasBetween {
                DatePicker("Od", selection: $editor.betweenFrom, displayedComponents: .hourAndMinute)
                DatePicker("Do", selection: $editor.betweenTo, displayedComponents: .hourAndMinute)
            }
            Toggle("Nie pomijaj: po uśpieniu odpal raz przegapiony termin", isOn: $editor.catchUp)
            Text(editor.nextTimeFireText).font(.callout).foregroundStyle(.secondary)
        }
    }
}
