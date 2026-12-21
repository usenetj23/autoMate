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
            .infoTip(L("Jak często wyzwalacz się odpala. „Co kilka minut” i „co kilka godzin” liczą od północy, „codziennie” odpala o jednej godzinie w zaznaczone dni, a „co tydzień” raz w tygodniu, w wybrany dzień."))
            switch editor.timeUnit {
            case .minutes:
                NumericTextField(editor: editor, field: .timeEvery, prompt: "1…1440")
                    .infoTip(L("Odstęp w minutach, od 1 do 1440. Terminy liczone są od północy: przy 15 wypadają o :00, :15, :30 i :45, a nie od chwili zapisania."))
            case .hours:
                NumericTextField(editor: editor, field: .timeEvery, prompt: "1…24")
                    .infoTip(L("Odstęp w godzinach, od 1 do 24, liczony od północy. Przykład: 3 daje 0:00, 3:00, 6:00 itd. (przy minucie 0)."))
                NumericTextField(editor: editor, field: .timeMinute, prompt: "0…59")
                    .infoTip(L("Minuta, w której wyzwalacz się odpala, od 0 do 59. Przykład: 30 przy odstępie 1 godziny daje 0:30, 1:30, 2:30 itd."))
            case .daily, .weekly:
                DatePicker("Godzina", selection: $editor.timeOfDay, displayedComponents: .hourAndMinute)
                    .infoTip(L("Godzina i minuta odpalenia, w każdy dzień zaznaczony niżej."))
            }
            HStack {
                Text(editor.timeUnit == .weekly ? L("Dzień tygodnia") : L("Dni tygodnia"))
                Spacer()
                ForEach(1...7, id: \.self) { day in
                    Toggle(Self.weekdayNames[day - 1], isOn: Binding(
                        get: { editor.isWeekdaySelected(day) }, set: { _ in editor.toggleWeekday(day) }))
                        .toggleStyle(.button)
                }
            }
            .infoTip(editor.timeUnit == .weekly
                     ? L("Dzień, w który wyzwalacz odpala się co tydzień; kliknij inny dzień, żeby go zmienić.")
                     : L("Dni, w które harmonogram działa; kliknij dzień, żeby go włączyć lub wyłączyć. Musi zostać zaznaczony co najmniej jeden."))
            Toggle("Tylko w przedziale godzin", isOn: $editor.hasBetween)
                .infoTip(L("Odpala tylko terminy mieszczące się między godziną „Od” a „Do” (obie włącznie). Przedział może przechodzić przez północ, np. 22:00–6:00."))
            if editor.hasBetween {
                DatePicker("Od", selection: $editor.betweenFrom, displayedComponents: .hourAndMinute)
                    .infoTip(L("Początek przedziału: najwcześniejsza godzina, o której wyzwalacz może się odpalić (włącznie)."))
                DatePicker("Do", selection: $editor.betweenTo, displayedComponents: .hourAndMinute)
                    .infoTip(L("Koniec przedziału: najpóźniejsza godzina, o której wyzwalacz może się odpalić (włącznie). Wcześniejsza niż „Od” oznacza przedział przez północ."))
            }
            Toggle("Nie pomijaj: po uśpieniu odpal raz przegapiony termin", isOn: $editor.catchUp)
                .infoTip(L("Gdy Mac spał w chwili terminu, po wybudzeniu wyzwalacz odpali się jeden raz, nawet jeśli przegapił kilka terminów. Wyłączone: przegapione terminy przepadają. Termin przegapiony przed ponownym uruchomieniem autoMate nie jest odtwarzany."))
            Text(editor.nextTimeFireText).font(.callout).foregroundStyle(.secondary)
        }
    }
}
