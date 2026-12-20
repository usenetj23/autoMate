import AutoMateCore
import AppKit
import AutoMateSources
import AutoMateTriggers
import SwiftUI

/// Wspólna lista wyboru (Wi-Fi, USB, wolumeny, kamery) z podpowiedzią „bez zaznaczenia: dowolny”.
struct ChoiceListSection: View {
    let editor: TriggerEditorModel
    let title: String
    let emptyText: String
    let anyHint: String
    var detail: (ChoiceRow) -> String? = { _ in nil }

    var body: some View {
        Section(title) {
            let rows = editor.choiceRows
            if rows.isEmpty { Text(emptyText).foregroundStyle(.secondary) }
            ForEach(rows) { row in
                ChoiceToggle(isOn: row.isSelected, toggle: { editor.toggleChoice(row.ref) }, title: row.ref.name) {
                    if let text = detail(row) { Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
            }
            Text(anyHint).font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct WiFiEditorSection: View {
    let editor: TriggerEditorModel
    @State private var manual = ""

    var body: some View {
        if editor.deniedPermission == .location {
            Section { PermissionNotice(permission: .location) }
        }
        ChoiceListSection(
            editor: editor, title: L("Sieci Wi-Fi"), emptyText: L("Brak znanych sieci (bez zgody na lokalizację system je ukrywa)."),
            anyHint: L("Bez zaznaczenia: dowolna sieć."),
            detail: { row in editor.isChoiceAvailable(row.ref) ? nil : L("poza zasięgiem") })
        Section("Dodaj sieć ręcznie") {
            HStack {
                TextField("Nazwa sieci (SSID)", text: $manual)
                Button("Dodaj") {
                    editor.addWiFiNetwork(manual)
                    manual = ""
                }
                .disabled(manual.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}

struct USBEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        ChoiceListSection(
            editor: editor, title: L("Urządzenia USB"), emptyText: L("Nie wykryto urządzeń USB."),
            anyHint: L("Bez zaznaczenia: dowolne urządzenie (huby i urządzenia wbudowane są pomijane)."),
            detail: { row in
                if editor.isCategory(row.ref) { return L("kategoria") }
                return editor.isNamePattern(row.ref) ? L("wzorzec nazwy") : (editor.isChoiceAvailable(row.ref) ? row.ref.id : L("odłączone · \(row.ref.id)"))
            })
        Section("Albo kategoria") {
            Menu("Dodaj kategorię") {
                ForEach(UsbCategory.allCases.filter { $0 != .other }, id: \.self) { category in
                    Button(TriggerEditorModel.usbCategoryTitle(category)) { editor.addUSBCategory(category) }
                }
            }
            Text("Pasuje każde urządzenie tej kategorii, także podłączone później. Kategoria wynika z klasy interfejsu USB.")
                .font(.callout).foregroundStyle(.secondary)
        }
        NamePatternRow(editor: editor)
    }
}

struct VolumeEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        ChoiceListSection(
            editor: editor, title: L("Dyski i wolumeny"), emptyText: L("Brak dysków zewnętrznych ani wolumenów sieciowych."),
            anyHint: L("Bez zaznaczenia: dowolny dysk zewnętrzny lub wolumen sieciowy."),
            detail: { row in editor.isNamePattern(row.ref) ? L("wzorzec nazwy") : (editor.isChoiceAvailable(row.ref) ? L("zamontowany") : L("odłączony")) })
        NamePatternRow(editor: editor)
    }
}

struct CameraEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        ChoiceListSection(
            editor: editor, title: L("Kamery"), emptyText: L("Nie wykryto kamer."),
            anyHint: L("Bez zaznaczenia: dowolna kamera. Wyzwalacz reaguje na to, że aplikacja zaczęła lub skończyła z niej korzystać."),
            detail: { row in editor.isNamePattern(row.ref) ? L("wzorzec nazwy") : (editor.isChoiceAvailable(row.ref) ? nil : L("niedostępna")) })
        NamePatternRow(editor: editor)
    }
}

struct SunEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        if editor.deniedPermission == .location {
            Section { PermissionNotice(permission: .location) }
        }
        Section("Słońce") {
            Picker("Zdarzenie", selection: $editor.sunEvent) {
                Text("Wschód").tag(SunEvent.sunrise)
                Text("Zachód").tag(SunEvent.sunset)
            }
            NumericTextField(editor: editor, field: .sunOffset, prompt: "0")
            Text("Ujemne przesunięcie to czas przed, dodatnie to czas po.").font(.callout).foregroundStyle(.secondary)
            Text(editor.nextSunFireText).font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct AudioEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        Section("Dźwięk") {
            NumericTextField(editor: editor, field: .audioMinPlaying, prompt: "0")
            Text("Dźwięk krótszy niż ten czas (np. dźwięki systemowe) nie odpala początku ani końca odtwarzania.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct FolderEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        Section("Folder lub plik") {
            HStack {
                Text(editor.folderPath.isEmpty ? L("Nie wybrano folderu ani pliku") : editor.folderPath)
                    .foregroundStyle(editor.folderPath.isEmpty ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button("Wybierz…") { choose() }
            }
            Text("Foldery chronione (Pulpit, Dokumenty, Pobrane) mogą wymagać zgody systemu przy pierwszej zmianie.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Wybierz")
        if !editor.folderPath.isEmpty { panel.directoryURL = URL(fileURLWithPath: editor.folderPath) }
        if panel.runModal() == .OK, let url = panel.url { editor.folderPath = url.path }
    }
}

struct HotkeyEditorSection: View {
    @Bindable var editor: TriggerEditorModel
    @State private var recording = false

    var body: some View {
        Section("Skrót klawiszowy") {
            HStack {
                Text(recording ? L("Naciśnij skrót (Esc: anuluj)…") : (editor.hotKey?.label ?? L("Brak")))
                    .font(.title3.monospaced())
                    .foregroundStyle(recording ? Color.accentColor : .primary)
                Spacer(minLength: 0)
                Button(recording ? "Anuluj" : "Nagraj skrót") { recording.toggle() }
            }
            .background(KeyCapture(isRecording: $recording) { editor.hotKey = $0 })
            Text("Skrót musi zawierać ⌘, ⌃ albo ⌥. Skrót zajęty przez inną aplikację nie zadziała.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Niewidoczne pole przechwytujące naciśnięcie klawiszy, gdy trwa nagrywanie.
private struct KeyCapture: NSViewRepresentable {
    @Binding var isRecording: Bool
    let onCapture: (HotKey) -> Void

    func makeNSView(context: Context) -> CaptureView { CaptureView() }

    func updateNSView(_ view: CaptureView, context: Context) {
        view.onKey = { event in
            if event.keyCode == 53 {                     // Esc
                isRecording = false
            } else if let key = HotKey.captured(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, flags: event.modifierFlags) {
                onCapture(key)
                isRecording = false
            }
        }
        if isRecording { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
        else if view.window?.firstResponder === view { DispatchQueue.main.async { view.window?.makeFirstResponder(nil) } }
    }

    final class CaptureView: NSView {
        var onKey: ((NSEvent) -> Void)?
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { onKey?(event) }
        /// ⌘ i ⌃ z klawiszem trafiają najpierw do menu; przechwytujemy je tu, żeby nie uruchomiły poleceń okna.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else { return false }
            onKey?(event)
            return true
        }
    }
}

struct PlaceEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        if editor.deniedPermission == .location {
            Section { PermissionNotice(permission: .location) }
        }
        Section("Miejsce") {
            ForEach(DecimalField.allCases, id: \.self) { field in
                TextField(field.label, text: Binding(
                    get: { editor.decimalText(field) },
                    set: { editor.setDecimalText($0, for: field) }), prompt: Text("np. 52,2297"))
                    .multilineTextAlignment(.trailing)
            }
            NumericTextField(editor: editor, field: .placeRadius, prompt: "200")
            PlaceMap(editor: editor)
            Button("Użyj bieżącej lokalizacji") { editor.useCurrentLocation() }
                .disabled(!editor.hasKnownLocation)
            Text(editor.hasKnownLocation
                 ? "Promień od 100 m do 100 km. „Przyjazd” przychodzi po wejściu do okręgu, „wyjazd” po wyjściu."
                 : "Lokalizacja nie jest jeszcze znana: zezwól autoMate na lokalizację albo wpisz współrzędne ręcznie (np. skopiowane z Map).")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct FileContentEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        Section("Plik") {
            HStack {
                Text(editor.contentPath.isEmpty ? L("Nie wybrano pliku") : editor.contentPath)
                    .foregroundStyle(editor.contentPath.isEmpty ? .secondary : .primary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Button("Wybierz…") { choose() }
            }
            Picker("Dopasowanie", selection: $editor.contentMode) {
                ForEach(TextPattern.Mode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            TextField("Wzorzec", text: $editor.contentValue)
            Text("„Pasuje” przychodzi, gdy początek pliku (do 1 MiB) zacznie spełniać wzorzec, „przestał pasować” gdy przestanie. Plik jest czytany dopiero po zmianie.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.prompt = L("Wybierz")
        if panel.runModal() == .OK, let url = panel.url { editor.contentPath = url.path }
    }
}

struct BLENearbyEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    private var nearbyHint: String {
        if !editor.nearbyFound.isEmpty { return L("Kliknij urządzenie, żeby użyć jego nazwy. Im bliżej zera dBm, tym silniejszy sygnał.") }
        if editor.hasScannedNearby && !editor.isScanningNearby && editor.nearbyScanError == nil {
            return L("Nie znaleziono urządzeń z nazwą. Sprawdź, czy Bluetooth jest włączony i czy urządzenie jest w pobliżu (wiele urządzeń reklamuje się bez nazwy).")
        }
        return L("Skanowanie trwa kilka sekund. Wybierz urządzenie z listy, a jego nazwa trafi do pola wyżej. Pokazane są tylko urządzenia, które podają nazwę.")
    }

    var body: some View {
        if editor.deniedPermission == .bluetooth {
            Section { PermissionNotice(permission: .bluetooth) }
        }
        Section("Urządzenie Bluetooth LE") {
            TextField("Fragment nazwy", text: $editor.bleName)
            Picker("Sygnał", selection: $editor.bleSignal) {
                ForEach(TriggerEditorModel.bleSignalPresets, id: \.rssi) { Text($0.label).tag($0.rssi) }
            }
            NumericTextField(editor: editor, field: .bleAbsent, prompt: "60")
            Text("Nazwa pochodzi z reklamy urządzenia (wiele telefonów reklamuje się bez nazwy). Skanowanie obciąża baterię, więc działa tylko, gdy ten wyzwalacz jest włączony.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Wykryj urządzenie") {
            HStack {
                Button(editor.isScanningNearby ? "Skanuję…" : "Skanuj w pobliżu") { Task { await editor.scanNearbyBluetooth() } }
                    .disabled(editor.isScanningNearby)
                if editor.isScanningNearby { ProgressView().controlSize(.small) }
            }
            if let error = editor.nearbyScanError { Text(error).font(.callout).foregroundStyle(.red) }
            ForEach(editor.nearbyFound) { device in
                Button { editor.useNearbyDevice(device) } label: {
                    HStack {
                        Text(device.name)
                        Spacer()
                        Text("\(device.rssi) dBm").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
            Text(nearbyHint)
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
