import AutoMateCore
import AutoMateTriggers
import SwiftUI

/// Formularz wyzwalacza. Rodzaj jest ustalony przy tworzeniu, więc listy wczytują się raz na otwarcie.
struct TriggerEditorView: View {
    let window: MainWindowModel
    @Bindable var editor: TriggerEditorModel
    @State private var isConfirmingDelete = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                header
                notices
                commonSection
                kindSection
                eventsSection
                IntermezzoSection(editor: editor, scope: .all)
                EngfSection(editor: editor, scope: .all)
                SpeakSection(editor: editor, scope: .all)
                NotificationSection(editor: editor, scope: .all)
                OwnActionsSection(editor: editor)
            }
            .formStyle(.grouped)
            Divider().overlay(Color.white.opacity(0.08))
            footer
        }
        .task { await editor.load() }
        .confirmationDialog(
            "Usunąć wyzwalacz „\(editor.draft.name)”?", isPresented: $isConfirmingDelete
        ) {
            Button("Usuń", role: .destructive) { window.deleteEditing() }
        }
    }

    // MARK: - Nagłówek

    private var header: some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: editor.draft.kind.symbol)
                    .font(.title)
                    .foregroundStyle(.tint)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(editor.draft.name.isEmpty ? L("Bez nazwy") : editor.draft.name)
                            .font(.title2.weight(.semibold))
                            .lineLimit(1)
                        Pill(
                            text: editor.draft.enabled ? L("włączony") : L("wyłączony"),
                            tint: editor.draft.enabled ? .green : .secondary)
                    }
                    Text(editor.draft.kind.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let run = window.list.lastRun(for: editor.draft.id) {
                        Text(window.lastRunText(run) + (run.outcome.failureMessage.map { L(" · błąd: \($0)") } ?? ""))
                            .font(.caption)
                            .foregroundStyle(run.outcome.failureMessage == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    /// Ostrzeżenia o elementach, których nie ma już w systemie.
    @ViewBuilder private var notices: some View {
        let missing = editor.missingReferences
        let renamed = editor.renamedShortcuts
        if !missing.isEmpty || !renamed.isEmpty {
            Section {
                ForEach(missing, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                ForEach(renamed, id: \.old) { item in
                    HStack {
                        Label("Skrót „\(item.old)” nazywa się teraz „\(item.new)”.", systemImage: "arrow.triangle.2.circlepath")
                            .foregroundStyle(.orange)
                        Spacer()
                        Button("Przepnij") { editor.relinkRenamedShortcuts() }
                    }
                }
            }
        }
    }

    // MARK: - Pola wspólne

    private var commonSection: some View {
        Section {
            TextField("Nazwa", text: $editor.draft.name)
            TextField("Grupa", text: $editor.groupText, prompt: Text("Brak"))
            ShortcutPicker(editor: editor, scope: .all)
            Toggle("Włączony", isOn: $editor.draft.enabled)
            Toggle("Uruchamiaj, gdy Mac jest zablokowany", isOn: $editor.draft.runWhenLocked)
            NumericTextField(editor: editor, field: .cooldown)
        }
    }

    @ViewBuilder private var kindSection: some View {
        switch editor.draft.kind {
        case .vpn: VPNEditorSection(editor: editor)
        case .calendar: CalendarEditorSection(editor: editor)
        case .app: AppEditorSection(editor: editor)
        case .power: PowerEditorSection(editor: editor)
        case .bluetooth: BluetoothEditorSection(editor: editor)
        case .window: WindowEditorSection(editor: editor)
        case .sleepWake, .screenLock, .session, .lid, .appearance: SimpleKindSection(editor: editor)
        case .monitor: MonitorEditorSection(editor: editor)
        case .time: TimeEditorSection(editor: editor)
        case .wifi: WiFiEditorSection(editor: editor)
        case .lan, .focus: SimpleKindSection(editor: editor)
        case .sun: SunEditorSection(editor: editor)
        case .usb: USBEditorSection(editor: editor)
        case .volume: VolumeEditorSection(editor: editor)
        case .messageReceived: MessageEditorSection(editor: editor)
        case .audio: AudioEditorSection(editor: editor)
        case .camera: CameraEditorSection(editor: editor)
        case .folder: FolderEditorSection(editor: editor)
        case .hotkey: HotkeyEditorSection(editor: editor)
        case .music: MusicEditorSection(editor: editor)
        case .activity, .intermezzo, .engf: SimpleKindSection(editor: editor)
        case .mouse: MouseEditorSection(editor: editor)
        case .capture: CaptureEditorSection(editor: editor)
        case .network: NetworkEditorSection(editor: editor)
        case .idle: IdleEditorSection(editor: editor)
        case .displayCount: DisplayCountEditorSection(editor: editor)
        case .audioOutput: AudioOutputEditorSection(editor: editor)
        case .pressure: PressureEditorSection(editor: editor)
        case .resource: ResourceEditorSection(editor: editor)
        case .place: PlaceEditorSection(editor: editor)
        case .fileContent: FileContentEditorSection(editor: editor)
        case .bleNearby: BLENearbyEditorSection(editor: editor)
        }
    }

    private var eventsSection: some View {
        Section("Zdarzenia") {
            EventPicker(options: editor.draft.kind.orderedEvents, selection: $editor.draft.events)
            VStack(alignment: .leading, spacing: 4) {
                Text("Słowa wejścia: \(wordsMarkup) trafiają do skrótu.")
                    .font(.callout)
                if editor.draft.kind.hasDetail {
                    Toggle("Dołącz szczegół: \(editor.draft.kind.detailDescription) w drugiej linii wejścia", isOn: $editor.draft.includeDetail)
                }
            }
        }
    }

    private var wordsMarkup: AttributedString {
        var out = AttributedString()
        for (index, word) in editor.inputWords.enumerated() {
            if index > 0 { out += AttributedString(", ") }
            var piece = AttributedString(word)
            piece.font = .callout.monospaced()
            out += piece
        }
        return out
    }

    // MARK: - Przyciski

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = firstProblem {
                Label(problem, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(editor.validationErrors.isEmpty ? Color.orange : Color.red)
                    .help(editor.validationErrors.joined(separator: "\n"))
                    .lineLimit(1)
            }
            if let message = window.notificationMessage {
                Text(message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack(spacing: 8) {
                if !editor.isNew {
                    Button("Usuń", role: .destructive) { isConfirmingDelete = true }
                }
                runNowControl
                Button("Wyślij testowe") { Task { await window.sendTestNotification() } }
                Spacer()
                Button("Anuluj") { window.cancelEditor() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(!editor.hasChanges)
                Button("Zapisz") { window.saveEditor() }
                    .buttonStyle(.themedPrimary)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!editor.validationErrors.isEmpty || !editor.hasChanges)
            }
        }
        .padding(12)
    }

    private var firstProblem: String? { editor.validationErrors.first ?? editor.missingActionWarning }

    @ViewBuilder private var runNowControl: some View {
        let events = editor.runnableEvents
        if events.count > 1 {
            Menu("Uruchom teraz") {
                ForEach(events, id: \.self) { event in
                    Button(event.label) { Task { await window.runNow(event) } }
                }
            }
            .fixedSize()
            .disabled(window.isRunningNow)
        } else {
            Button("Uruchom teraz") {
                if let event = events.first { Task { await window.runNow(event) } }
            }
            .disabled(events.isEmpty || window.isRunningNow)
            .help(editor.hasChanges ? "Najpierw zapisz zmiany." : "")
        }
    }
}

/// Opcjonalne powiadomienie: tytuł i treść z podpowiedzią tokenów, podgląd po rozwinięciu.
struct NotificationSection: View {
    let editor: TriggerEditorModel
    let scope: ActionScope

    private var template: NotifyTemplate? { editor.action(scope)?.notify }

    private var isOn: Binding<Bool> {
        Binding(
            get: { template != nil },
            set: { editor.setNotify($0 ? editor.defaultNotify : nil, scope: scope) })
    }

    private func field(_ keyPath: WritableKeyPath<NotifyTemplate, String>) -> Binding<String> {
        Binding(
            get: { template?[keyPath: keyPath] ?? "" },
            set: { value in
                guard var updated = template else { return }
                updated[keyPath: keyPath] = value
                editor.setNotify(updated, scope: scope)
            })
    }

    var body: some View {
        Section("Powiadomienie") {
            Toggle("Wyślij też powiadomienie", isOn: isOn)
            if template != nil {
                TextField("Tytuł", text: field(\.title))
                TextField("Treść", text: field(\.body))
                Text("Tokeny: {event}, {detail}, {item}, {trigger}")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if scope == .all { preview }
            }
        }
    }

    private var preview: some View {
        let sample = editor.testNotification
        return VStack(alignment: .leading, spacing: 2) {
            Text(sample.title).font(.callout.weight(.semibold)).lineLimit(1)
            Text(sample.body).font(.callout).lineLimit(2)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 300, alignment: .leading)
        .themedSurface(cornerRadius: 12)
        .shadow(color: .black.opacity(0.2), radius: 4, y: 2)
        .accessibilityLabel("Podgląd powiadomienia")
    }
}

/// Osobny skrót lub powiadomienie dla wybranego zdarzenia (zastępuje akcję domyślną).
struct OwnActionsSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        let events = editor.ownActionEvents
        if events.count > 1 || !editor.draft.eventActions.isEmpty {
            Section("Osobna akcja dla zdarzenia") {
                ForEach(events, id: \.self) { event in
                    Toggle(editor.draft.events.contains(event) ? event.label : L("\(event.label) (zdarzenie niezaznaczone)"), isOn: Binding(
                        get: { editor.hasOwnAction(event) },
                        set: { editor.setOwnAction($0, event: event) }))
                    if editor.hasOwnAction(event) {
                        ShortcutPicker(editor: editor, scope: .event(event), title: L("Skrót: \(event.label)"))
                        IntermezzoSection(editor: editor, scope: .event(event), compact: true)
                        EngfSection(editor: editor, scope: .event(event), compact: true)
                        SpeakSection(editor: editor, scope: .event(event), compact: true)
                        OwnNotificationFields(editor: editor, event: event)
                    }
                }
            }
        }
    }
}

private struct OwnNotificationFields: View {
    let editor: TriggerEditorModel
    let event: TriggerEvent

    private var scope: ActionScope { .event(event) }
    private var template: NotifyTemplate? { editor.action(scope)?.notify }

    var body: some View {
        Toggle("Powiadomienie: \(event.label)", isOn: Binding(
            get: { template != nil },
            set: { editor.setNotify($0 ? editor.defaultNotify : nil, scope: scope) }))
        if let template {
            TextField("Tytuł", text: Binding(
                get: { template.title },
                set: { editor.setNotify(NotifyTemplate(title: $0, body: template.body), scope: scope) }))
            TextField("Treść", text: Binding(
                get: { template.body },
                set: { editor.setNotify(NotifyTemplate(title: template.title, body: $0), scope: scope) }))
        }
    }
}
