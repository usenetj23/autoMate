import AutoMateCore
import AutoMateSources
import AutoMateTriggers
import SwiftUI

struct MusicEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        Section("Utwór") {
            Picker("Pole", selection: $editor.musicField) {
                Text("Tytuł").tag(MusicField.title)
                Text("Wykonawca").tag(MusicField.artist)
                Text("Album").tag(MusicField.album)
                Text("Gatunek").tag(MusicField.genre)
            }
            Picker("Dopasowanie", selection: $editor.musicMode) {
                ForEach(TextPattern.Mode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            TextField("Wzorzec", text: $editor.musicValue)
            Text("Działa z Apple Music i Spotify. Spotify nie podaje gatunku.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct MouseEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    private static let modifiers: [(String, Int)] = [
        ("⌃", HotKey.control), ("⌥", HotKey.option), ("⇧", HotKey.shift), ("⌘", HotKey.command),
    ]

    var body: some View {
        Section("Przycisk myszy") {
            Picker("Przycisk", selection: $editor.mouseButton) {
                Text("Lewy").tag(0)
                Text("Prawy").tag(1)
                Text("Środkowy").tag(2)
                Text("Czwarty").tag(3)
                Text("Piąty").tag(4)
            }
            HStack {
                Text("Z klawiszami")
                Spacer()
                ForEach(Self.modifiers, id: \.1) { label, mask in
                    Toggle(label, isOn: Binding(
                        get: { editor.isMouseModifierOn(mask) }, set: { _ in editor.toggleMouseModifier(mask) }))
                        .toggleStyle(.button)
                }
            }
            Text("Klawisze muszą być dokładnie te zaznaczone. Lewy przycisk bez klawiszy odpalałby skrót przy każdym kliknięciu.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct CaptureEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        Section("Co jest w użyciu") {
            Picker("Urządzenie", selection: $editor.captureKind) {
                Text("Kamera").tag(CaptureKind.camera)
                Text("Mikrofon").tag(CaptureKind.microphone)
                Text("Kamera lub mikrofon").tag(CaptureKind.either)
            }
            Text("Zdarzenie „włączona” przychodzi, gdy zaczyna się korzystanie, a „wyłączona”, gdy kończy się ostatnie.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct NetworkEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        Section("Połączenie") {
            Picker("Interfejs", selection: $editor.networkInterface) {
                Text("Internet").tag(NetworkInterfaceKind.internet)
                Text("Wi-Fi").tag(NetworkInterfaceKind.wifi)
                Text("Ethernet").tag(NetworkInterfaceKind.ethernet)
                Text("Komórkowe").tag(NetworkInterfaceKind.cellular)
                Text("Pętla zwrotna").tag(NetworkInterfaceKind.loopback)
            }
            Text("„Internet” oznacza, że system ma działającą trasę do sieci. Pozostałe oznaczają dostępność danego interfejsu.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct IdleEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        Section("Bezczynność") {
            NumericTextField(editor: editor, field: .idleMinutes, prompt: "1…1440")
            Text("Liczy się czas bez klawiatury i myszy. Powrót jest wykrywany co kilka sekund, ale tylko w trakcie bezczynności.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct DisplayCountEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        Section("Monitory") {
            NumericTextField(editor: editor, field: .displayMinimum, prompt: "1…16")
            Text("Wbudowany ekran też się liczy. „Podłączony” znaczy, że liczba monitorów osiągnęła próg.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct AudioOutputEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        Section("Rodzaj wyjścia") {
            Picker("Rodzaj", selection: $editor.audioOutputKind) {
                Text("Dowolne").tag(AudioOutputKind.any)
                Text("Słuchawki (gniazdo)").tag(AudioOutputKind.headphones)
                Text("Bluetooth (np. AirPods)").tag(AudioOutputKind.bluetooth)
                Text("AirPlay").tag(AudioOutputKind.airplay)
                Text("Głośniki wbudowane").tag(AudioOutputKind.builtin)
                Text("USB").tag(AudioOutputKind.usb)
            }
            Text("Zaznaczone poniżej urządzenia mają pierwszeństwo przed rodzajem.").font(.callout).foregroundStyle(.secondary)
        }
        ChoiceListSection(
            editor: editor, title: L("Konkretne urządzenia"), emptyText: L("Nie wykryto urządzeń wyjścia."),
            anyHint: L("Bez zaznaczenia liczy się tylko wybrany rodzaj."),
            detail: { row in editor.isChoiceAvailable(row.ref) ? nil : L("niedostępne") })
    }
}

struct PressureEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        Section("Obciążenie") {
            Picker("Wskaźnik", selection: $editor.pressureMetric) {
                Text("Stan termiczny").tag(PressureMetric.thermal)
                Text("Presja pamięci").tag(PressureMetric.memory)
            }
            Picker("Od poziomu", selection: $editor.pressureLevel) {
                ForEach(Array(PressureSpec.levels(editor.pressureMetric)), id: \.self) { level in
                    Text(TriggerEditorModel.pressureLevelName(editor.pressureMetric, level)).tag(level)
                }
            }
            Text("Zdarzenie „próg osiągnięty” przychodzi po wejściu na wybrany poziom lub wyżej, a „próg opuszczony” po powrocie poniżej.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

/// Pole „albo po fragmencie nazwy” dla USB, dysków i kamer.
struct NamePatternRow: View {
    let editor: TriggerEditorModel
    @State private var text = ""

    var body: some View {
        Section("Albo po fragmencie nazwy") {
            HStack {
                TextField("Fragment nazwy", text: $text)
                Button("Dodaj") {
                    editor.addNamePattern(text)
                    text = ""
                }
                .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Text("Pasuje każde urządzenie, w którego nazwie jest ten fragment, także podłączone później.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct ResourceEditorSection: View {
    @Bindable var editor: TriggerEditorModel

    var body: some View {
        Section("Wolne zasoby") {
            Picker("Wskaźnik", selection: $editor.resourceMetric) {
                Text("Wolne miejsce na dysku (GB)").tag(ResourceMetric.freeDisk)
                Text("Dostępna pamięć (%)").tag(ResourceMetric.freeMemory)
            }
            NumericTextField(editor: editor, field: .resourceThreshold, prompt: editor.resourceMetric == .freeMemory ? "1…99" : "GB")
            Text("„Próg osiągnięty” przychodzi, gdy wartość spadnie poniżej progu, a „próg opuszczony” po powrocie na próg lub powyżej. Wartości są sprawdzane co minutę.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
