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
            .infoTip(L("Która informacja o odtwarzanym utworze ma być sprawdzana. Wybierz tytuł, wykonawcę, album albo gatunek."))
            Picker("Dopasowanie", selection: $editor.musicMode) {
                ForEach(TextPattern.Mode.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .infoTip(L("Jak porównać tekst z wzorcem: zawiera, zaczyna się od, jest równy albo wyrażenie regularne (regex). Wielkość liter nie ma znaczenia."))
            TextField("Wzorzec", text: $editor.musicValue)
                .infoTip(L("Tekst, którego szukasz w wybranym polu, np. „Chopin”. „Utwór zaczął grać” przychodzi, gdy grany utwór zaczyna pasować, a „Utwór przestał grać”, gdy przestaje."))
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
            .infoTip(L("Przycisk myszy, którego kliknięcie uruchamia wyzwalacz. Czwarty i piąty to boczne przyciski myszy wieloprzyciskowej."))
            HStack {
                Text("Z klawiszami")
                Spacer()
                ForEach(Self.modifiers, id: \.1) { label, mask in
                    Toggle(label, isOn: Binding(
                        get: { editor.isMouseModifierOn(mask) }, set: { _ in editor.toggleMouseModifier(mask) }))
                        .toggleStyle(.button)
                }
            }
            .infoTip(L("Klawisze, które trzeba trzymać podczas kliknięcia: ⌃ Control, ⌥ Option, ⇧ Shift, ⌘ Command. Kliknij symbol, żeby go zaznaczyć lub odznaczyć."))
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
            .infoTip(L("Które urządzenie obserwować. Wyzwalacz reaguje, gdy dowolna aplikacja zacznie albo przestanie go używać."))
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
            .infoTip(L("Połączenie, którego dostępność obserwujesz. Zwykle wybierz „Internet”; pozostałe sprawdzają konkretny rodzaj łącza (Wi-Fi, kabel, sieć komórkowa)."))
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
                .infoTip(L("Po ilu minutach bez ruchu wyzwalacz uznaje, że nie ma Cię przy Macu. Wpisz od 1 do 1440 (24 godziny)."))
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
                .infoTip(L("Próg liczby monitorów, od 1 do 16. Np. 2: „Połączenie” przychodzi po podłączeniu drugiego ekranu, a „Rozłączenie”, gdy zostanie mniej niż 2."))
            Text("Wbudowany ekran też się liczy. „Połączenie” znaczy, że liczba monitorów osiągnęła próg, a „Rozłączenie”, że spadła poniżej niego.")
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
            .infoTip(L("Rodzaj urządzenia, na które system wysyła dźwięk. Wyzwalacz reaguje, gdy wyjściem dźwięku stanie się (albo przestanie być) urządzenie tego rodzaju; „Dowolne” liczy każdą zmianę."))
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
            .infoTip(L("Co obserwować: stan termiczny (Mac się grzeje i zwalnia) albo presję pamięci (brakuje wolnej pamięci RAM)."))
            Picker("Od poziomu", selection: $editor.pressureLevel) {
                ForEach(Array(PressureSpec.levels(editor.pressureMetric)), id: \.self) { level in
                    Text(TriggerEditorModel.pressureLevelName(editor.pressureMetric, level)).tag(level)
                }
            }
            .infoTip(L("Najniższy poziom, który ma uruchomić wyzwalacz; wyższe też się liczą. Stan termiczny: podwyższony, poważny, krytyczny; pamięć: ostrzeżenie, krytyczna."))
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
                    .infoTip(L("Wpisz część nazwy urządzenia, np. „SanDisk”, i kliknij „Dodaj”. Wielkość liter nie ma znaczenia."))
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
            .infoTip(L("Co obserwować: wolne miejsce na dysku startowym w GB albo dostępną pamięć RAM w procentach."))
            NumericTextField(editor: editor, field: .resourceThreshold, prompt: editor.resourceMetric == .freeMemory ? "1…99" : "GB")
                .infoTip(L("Wartość progu jako liczba całkowita: dla pamięci procent od 1 do 99, dla dysku gigabajty od 1, np. 20."))
            Text("„Próg osiągnięty” przychodzi, gdy wartość spadnie poniżej progu, a „próg opuszczony” po powrocie na próg lub powyżej. Wartości są sprawdzane co minutę.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}
