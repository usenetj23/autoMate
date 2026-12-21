import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import SwiftUI

/// Kalendarze z kontem i kolorem, wzorzec tytułu, podgląd 7 dni i przesunięcia.
struct CalendarEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        if editor.calendarsDenied {
            Section { PermissionNotice(permission: .calendars) }
        }
        if !editor.calendarsDenied || !editor.calendars.isEmpty { calendarsSection }
        titleSection
        previewSection
        offsetsSection
    }

    private var calendarsSection: some View {
        Section("Kalendarze w systemie") {
            if let error = editor.loadError[.calendars], !editor.calendarsDenied {
                Text(error).foregroundStyle(.red)
            }
            ForEach(editor.calendars, id: \.id) { calendar in
                ChoiceToggle(
                    isOn: editor.isCalendarSelected(calendar), toggle: { editor.toggleCalendar(calendar) },
                    title: calendar.name
                ) {
                    Circle()
                        .fill(Color(hex: calendar.colorHex) ?? .secondary)
                        .frame(width: 8, height: 8)
                    Text(calendar.source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    private var titleSection: some View {
        Section {
            Picker("Tytuł", selection: $editor.calendarTitleMode) {
                ForEach(TextPattern.Mode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .infoTip(L("Jak porównać tytuł wydarzenia ze wzorcem: zawiera, zaczyna się od, jest równy albo wyrażenie regularne (regex). Wielkość liter nie ma znaczenia."))
            TextField("Wzorzec", text: $editor.calendarTitleValue, prompt: Text("puste = wszystkie wydarzenia"))
                .infoTip(L("Tekst, którego szukasz w tytule, np. „Daily” albo „Spotkanie”. Kliknięcie wydarzenia na liście niżej wstawia jego tytuł. Pasujące wydarzenia są podświetlone."))
            Toggle("Także wydarzenia całodniowe", isOn: $editor.includeAllDay)
                .infoTip(L("Włączone: wydarzenia na cały dzień (urlopy, urodziny) też odpalają wyzwalacz. Domyślnie są pomijane."))
        }
    }

    private var previewSection: some View {
        Section {
            if let error = editor.loadError[.events], !editor.calendarsDenied {
                Text(error).foregroundStyle(.red)
            }
            let items = editor.visiblePreview
            if items.isEmpty {
                Text("Brak wydarzeń w najbliższych 7 dniach.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(items, id: \.event.occurrenceID) { item in
                            EventRow(editor: editor, event: item.event, matches: item.matches)
                        }
                    }
                }
                .frame(maxHeight: 220)
            }
        } header: {
            Text("Najbliższe wydarzenia (7 dni)")
        } footer: {
            summary
        }
    }

    private var summary: some View {
        HStack(spacing: 4) {
            Text(editor.matchSummary).fontWeight(.medium)
            if let next = editor.nextFire {
                Text("· Najbliższe: \(editor.whenText(next))")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private var offsetsSection: some View {
        Section {
            NumericTextField(editor: editor, field: .startOffset)
                .infoTip(L("O ile minut przesunąć zdarzenie „Start” względem początku wydarzenia. Wartość dodatnia opóźnia, 0 to dokładnie na początku."))
            NumericTextField(editor: editor, field: .endOffset)
                .infoTip(L("O ile minut przesunąć zdarzenie „Koniec” względem końca wydarzenia: ujemne przed końcem, dodatnie po nim, 0 dokładnie na końcu."))
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Ujemne = przed czasem: −5 uruchamia skrót 5 minut przed startem.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let warning = editor.emptyWindowWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        }
    }
}

/// Wpis podglądu: pasujące podświetlone, kliknięcie bierze tytuł jako wzorzec.
private struct EventRow: View {
    let editor: TriggerEditorModel
    let event: CalendarEvent
    let matches: Bool

    var body: some View {
        Button {
            editor.adoptTitle(from: event)
        } label: {
            HStack(spacing: 8) {
                Text(editor.whenText(event.start))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 92, alignment: .leading)
                Circle()
                    .fill(Color(hex: editor.colorHex(forEvent: event)) ?? .secondary)
                    .frame(width: 8, height: 8)
                Text(event.title).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(matches ? Color.accentColor.opacity(0.18) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Użyj tego tytułu jako wzorca")
    }

    private var detail: String {
        let length = event.isAllDay ? L("cały dzień") : WhenText.duration(from: event.start, to: event.end)
        return [length, event.location].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
