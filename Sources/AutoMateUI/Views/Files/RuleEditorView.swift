import AutoMateCore
import AutoMateFiles
import SwiftUI

/// Edytor jednej reguły: nazwa, warunki (drzewo), akcje, ostrzeżenia i zapis. Szkic żyje w `FileRuleEditorModel` trzymanym przez
/// `FileRulesModel`, więc nawigacja nie gubi niezapisanych zmian bez pytania.
struct RuleEditorScreen: View {
    let model: FileRulesModel
    let editor: FileRuleEditorModel
    let folderID: UUID

    var body: some View {
        VStack(spacing: 0) {
            form
            EditorFooter(
                problem: editor.errors.first ?? editor.warnings.first, problemIsError: !editor.errors.isEmpty,
                onDelete: editor.isNew ? nil : { delete() },
                // „Anuluj” wraca do folderu; przy zmianach okno pyta o ich porzucenie (`pendingRoute`)
                canCancel: true, onCancel: { model.select(.folder(folderID)) },
                canSave: editor.canSave, onSave: save)
        }
    }

    private var form: some View {
        Form {
            header
            if editor.isReadOnly { notice(L("Ta reguła jest zablokowana: zawiera część, której ta wersja programu nie zna. Można ją tylko oglądać, włączyć albo usunąć z listy."), tint: .orange) }
            if editor.hasNeverGate { gateNotice }
            Section("Jeśli") {
                ConditionNodeView(editor: editor, path: [])
            }
            Section("Wtedy") {
                ForEach(Array(editor.draft.actions.enumerated()), id: \.offset) { index, action in
                    ActionRow(editor: editor, index: index, action: action)
                }
                Menu("Dodaj akcję") {
                    ForEach(Array(FileRuleEditorModel.actionGroups.enumerated()), id: \.offset) { index, group in
                        ForEach(group) { kind in Button(kind.title) { editor.addAction(kindID: kind.id) } }
                        if index < FileRuleEditorModel.actionGroups.count - 1 { Divider() }
                    }
                }
                .disabled(editor.isReadOnly)
            }
            Section {
                Toggle("Po wykonaniu przekaż plik do następnej reguły", isOn: Binding(get: { editor.draft.continueMatching }, set: editor.setContinueMatching))
                    .infoTip(L("Włącz, gdy plik ma obsłużyć kilka reguł po kolei, np. ta nadaje tag, a następna go przenosi. Gdy akcja przeniesie plik do Kosza albo się nie uda, plik dalej nie idzie."))
                    .disabled(editor.isReadOnly)
            } footer: {
                Text("Bez tego pierwsza pasująca reguła kończy obsługę pliku. Kolejna reguła zobaczy plik pod nową nazwą i w nowym miejscu.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !editor.errors.isEmpty || !editor.warnings.isEmpty {
                Section {
                    ForEach(editor.errors, id: \.self) { Label($0, systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.callout) }
                    ForEach(editor.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var header: some View {
        Section("Reguła") {
            TextField("Nazwa", text: Binding(get: { editor.draft.name }, set: editor.setName))
                .infoTip(L("Nazwa reguły widoczna na liście reguł i w historii. Nie może być pusta."))
                .disabled(editor.isReadOnly)
            Toggle("Reguła jest włączona", isOn: Binding(get: { editor.draft.enabled }, set: editor.setEnabled))
                .infoTip(L("Wyłączona reguła zostaje na liście, ale nie sprawdza plików. Wyłącz ją, żeby wstrzymać regułę bez usuwania."))
                .disabled(editor.isReadOnly)
            if let note = editor.displayNote { Text(note).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var gateNotice: some View {
        Section {
            HStack(alignment: .top) {
                Image(systemName: "hand.raised.fill").foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ta reguła ma bramkę „nigdy” z importu z Hazela: pierwszy warunek (pusta grupa „którykolwiek”) nigdy nie jest spełniony, więc reguła nic nie zrobi.")
                        .font(.callout)
                    Button("Usuń bramkę (gdy poprawisz regułę)") { editor.removeNeverGate() }.controlSize(.small)
                }
            }
        }
    }

    private func notice(_ text: String, tint: Color) -> some View {
        Section { Label(text, systemImage: "info.circle.fill").font(.callout).foregroundStyle(tint) }
    }

    private func save() { Task { await model.saveEditor() } }

    private func delete() { FilesActions.deleteRule(editor.draft, in: folderID, model) }
}

// MARK: - Warunki

struct ConditionNodeView: View {
    let editor: FileRuleEditorModel
    let path: [Int]

    var body: some View {
        switch editor.node(at: path) {
        case .group(let mode, let children)?:
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Picker("Spełnione muszą być", selection: Binding(get: { mode }, set: { editor.setGroupMode(at: path, $0) })) {
                        ForEach(GroupMode.allCases, id: \.self) { Text(FileRuleTitles.group($0)).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .infoTip(L("Jak łączyć warunki poniżej: „wszystkie” (każdy musi być spełniony), „którykolwiek” (wystarczy jeden) albo „żaden” (żaden nie może być spełniony). Przyciskiem „Grupa” zagnieździsz kolejne warunki z własnym sposobem łączenia."))
                    if !path.isEmpty { insertButton; removeButton }
                }
                ForEach(Array(children.indices), id: \.self) { index in
                    ConditionNodeView(editor: editor, path: path + [index])
                        .padding(.leading, 12)
                }
                HStack {
                    Button { editor.addCondition(at: path) } label: { Label("Warunek", systemImage: "plus") }
                    Button { editor.addGroup(at: path) } label: { Label("Grupa", systemImage: "plus.square.on.square") }
                }
                .buttonStyle(.borderless)
                .disabled(editor.isReadOnly)
                if path.isEmpty, children.isEmpty {
                    Text("Bez warunków reguła pasuje do każdego pliku.").font(.caption).foregroundStyle(.secondary)
                }
            }
        case .leaf(let condition)?:
            LeafConditionView(editor: editor, path: path, condition: condition)
        case nil:
            EmptyView()
        }
    }

    /// „+” w wierszu grupy: nowy warunek pod nią, na jej poziomie.
    private var insertButton: some View {
        Button { editor.insertCondition(after: path) } label: { Image(systemName: "plus.circle") }
            .buttonStyle(.borderless)
            .help("Dodaj warunek pod tym wierszem")
            .accessibilityLabel("Dodaj warunek pod grupą")
            .disabled(editor.isReadOnly)
    }

    private var removeButton: some View {
        Button { editor.removeNode(at: path) } label: { Image(systemName: "minus.circle") }
            .buttonStyle(.borderless)
            .help("Usuń")
            .accessibilityLabel("Usuń")
            .disabled(editor.isReadOnly)
    }
}

private struct LeafConditionView: View {
    let editor: FileRuleEditorModel
    let path: [Int]
    let condition: Condition

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Picker("Atrybut", selection: Binding(get: { condition.attribute }, set: { editor.setAttribute(at: path, $0) })) {
                ForEach(Array(FileAttribute.menuGroups.enumerated()), id: \.offset) { index, group in
                    ForEach(group, id: \.self) { Text(FileRuleTitles.attribute($0)).tag($0) }
                    if index < FileAttribute.menuGroups.count - 1 { Divider() }
                }
            }
            .labelsHidden()
            .frame(width: 230, alignment: .leading)
            .infoTip(Self.tip(condition.attribute))
            if condition.attribute == .other { SpotlightKeyButton(editor: editor, path: path, key: condition.key ?? "") }
            if condition.attribute == .gpsPlace, !SystemPlaceNamer.isEnabled {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    .help("Nazwy miejsc są wyłączone (Ustawienia → Prywatność): warunek jest „nieznany” i nie pasuje.")
            }
            if condition.attribute == .contentField || condition.attribute == .customField {
                TextField("nazwa pola", text: Binding(get: { condition.key ?? "" }, set: { editor.setKey(at: path, $0) }))
                    .textFieldStyle(.roundedBorder).frame(width: 110)
                    .help("Nazwa własnego atrybutu: w akcjach użyj {field.\(condition.key ?? "nazwa")}, w warunkach „Pole z treści”.")
            }
            Toggle("nie", isOn: Binding(get: { condition.negated }, set: { editor.setNegated(at: path, $0) }))
                .toggleStyle(.checkbox)
                .help("Odwróć warunek")
                .infoTip(L("Odwraca warunek: pasuje, gdy warunek nie jest spełniony, np. „nie” + „zawiera” = „nie zawiera”. Warunek, którego nie da się sprawdzić (np. brak daty, nieodczytana treść), nie pasuje także po odwróceniu."))
            Picker("Operator", selection: Binding(get: { condition.op }, set: { editor.setOperator(at: path, $0) })) {
                ForEach(editor.operators(at: path), id: \.op) { Text(FileRuleTitles.op($0.op)).tag($0.op) }
            }
            .labelsHidden()
            .frame(width: 190, alignment: .leading)
            ValueEditor(editor: editor, path: path, condition: condition)
            Button { editor.insertCondition(after: path) } label: { Image(systemName: "plus.circle") }
                .buttonStyle(.borderless)
                .help("Dodaj warunek pod tym wierszem")
                .accessibilityLabel("Dodaj warunek pod tym wierszem")
            Button { editor.removeNode(at: path) } label: { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Usuń warunek")
        }
        .disabled(editor.isReadOnly)
    }

    /// Opis atrybutu warunku: co sprawdza i jak ustawić wartość obok.
    static func tip(_ attribute: FileAttribute) -> String {
        switch attribute {
        case .name: L("Sprawdza nazwę pliku bez rozszerzenia; wielkość liter nie ma znaczenia. Przy „jest równe” pasuje też pełna nazwa z rozszerzeniem.")
        case .fileName: L("Sprawdza pełną nazwę pliku z rozszerzeniem, np. raport.pdf. Wielkość liter nie ma znaczenia, także w wyrażeniu regularnym.")
        case .fileExtension: L("Sprawdza rozszerzenie pliku. Wpisz je bez kropki, np. pdf (kropka na początku jest pomijana); wielkość liter nie ma znaczenia.")
        case .kind: L("„jest typu” porównuje typ pliku (UTI), np. public.image dla każdego obrazu albo com.adobe.pdf. „jest równe” porównuje opis rodzaju z Findera, np. Dokument PDF.")
        case .size: L("Porównuje rozmiar pliku. Wpisz liczbę całkowitą i wybierz jednostkę (1 KB = 1024 B).")
        case .dateAdded: L("Data, kiedy plik trafił do folderu. Wybierz np. „w ciągu ostatnich” i podaj liczbę z jednostką; pliki starsze niż 30 dni złapiesz tym samym warunkiem z zaznaczonym „nie”.")
        case .dateCreated: L("Data utworzenia pliku. Wybierz np. „w ciągu ostatnich” i podaj liczbę z jednostką albo „jest przed” lub „jest po” z datą i godziną.")
        case .dateModified: L("Data ostatniej zmiany treści pliku. Wybierz np. „w ciągu ostatnich” i podaj liczbę z jednostką albo „jest przed” lub „jest po” z datą i godziną.")
        case .dateLastOpened: L("Data, kiedy plik był ostatnio otwarty. Pliku, którego nikt nie otwierał, nie da się porównać: warunek wtedy nie pasuje.")
        case .dateLastMatched: L("Kiedy ta reguła ostatnio zadziałała na tym pliku. „jest puste” pasuje, gdy jeszcze nigdy nie zadziałała.")
        case .tags: L("„zawiera” pasuje, gdy plik ma tag Findera o dokładnie tej nazwie (bez względu na wielkość liter). „jest puste” pasuje do plików bez tagów.")
        case .colorLabel: L("Pasuje, gdy plik ma wybrany kolor etykiety Findera. „Brak” oznacza plik bez etykiety.")
        case .comment: L("Sprawdza komentarz z okna Informacje w Finderze. Wpisz tekst albo wybierz „jest puste”.")
        case .contents: L("Sprawdza tekst wewnątrz pliku: pliki tekstowe, PDF (do 50 stron) i tekst rozpoznany na obrazach. Gdy treści nie da się odczytać, warunek nie pasuje.")
        case .isLocked: L("Pasuje do plików zablokowanych w Finderze (Informacje → Zablokowany). Zaznacz „nie”, żeby wybrać pliki niezablokowane.")
        case .sourceURL: L("Adres, z którego plik pobrano (zapisuje go np. przeglądarka). Wpisz fragment adresu, np. github.com, albo wybierz „jest puste”.")
        case .anyFile: L("Pasuje do każdego pliku. Nie wymaga wartości.")
        case .currentTime: L("Sprawdza godzinę w chwili sprawdzania pliku, a nie datę pliku. Ustaw godzinę i minutę; „jest po 9:00” pasuje od 9:01.")
        case .subfolderDepth: L("Jak głęboko plik leży pod obserwowanym folderem: 0 to plik bezpośrednio w folderze, 1 w jego podfolderze itd. Wpisz liczbę całkowitą.")
        case .subItemCount: L("Dla folderów: ile elementów leży bezpośrednio w środku (bez plików systemowych). Np. „jest równe 0” wybiera puste foldery.")
        case .passesShell, .passesAppleScript, .passesJavaScript:
            L("Warunek spełnia plik, dla którego Twój skrypt kończy się kodem 0. Kliknij „Skrypt…”, żeby go wpisać; ścieżka pliku jest argumentem 1.")
        case .other: L("Dowolny atrybut z indeksu Spotlight, np. kMDItemDurationSeconds. Wybierz go przyciskiem obok, a potem porównaj tekst albo liczbę.")
        case .dateTaken: L("Data zrobienia zdjęcia zapisana w pliku (EXIF). Wybierz np. „w ciągu ostatnich” z liczbą i jednostką albo „jest przed” lub „jest po” z datą.")
        case .gpsLocation: L("Pasuje do zdjęć zrobionych w promieniu od punktu (GPS z EXIF). Wpisz szerokość i długość w stopniach (np. 52,2297 i 21,0122) i promień w km albo wskaż punkt na mapie; „jest puste” wybiera zdjęcia bez GPS.")
        case .gpsPlace: L("Porównuje nazwę miasta, regionu i kraju, w którym zrobiono zdjęcie, np. Kraków. Wymaga włączonych nazw miejsc w Ustawieniach → Prywatność.")
        case .contentField: L("Model AI na tym Macu szuka w treści pliku informacji, którą opiszesz, np. numer konta. Wpisz nazwę pola (litery, cyfry, „_”), a znalezioną wartość wstawisz w akcjach jako {field.nazwa}. Treść nie opuszcza Maca.")
        case .customField: L("Sprawdza wartość pola znalezionego wcześniej warunkiem „Treść zawiera pole”. Wpisz tę samą nazwę pola i porównaj wartość z tekstem albo wybierz „jest puste”.")
        }
    }
}

private struct ValueEditor: View {
    let editor: FileRuleEditorModel
    let path: [Int]
    let condition: Condition

    var body: some View {
        switch condition.value {
        case .none:
            EmptyView()
        case .text(let text):
            if condition.attribute == .contentField {
                TextField("opis informacji, np. numer konta", text: Binding(get: { text }, set: { editor.setText(at: path, $0) }))
                    .labelsHidden().textFieldStyle(.roundedBorder)
                if let reason = SystemFieldExtractor.unavailableReason() {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(reason + L(" Do czasu udostępnienia modelu warunek jest „nieznany” i nie pasuje."))
                }
            } else if let language = condition.attribute.scriptLanguage {
                ConditionScriptButton(language: language, text: text) { editor.setText(at: path, $0) }
            } else {
                TextField("wartość", text: Binding(get: { text }, set: { editor.setText(at: path, $0) }))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
            }
        case .number(let number):
            if condition.attribute == .currentTime {
                DatePicker("Godzina", selection: Binding(
                    get: { Calendar.current.date(bySettingHour: Int(number) / 60, minute: Int(number) % 60, second: 0, of: Date()) ?? Date() },
                    set: { let c = Calendar.current.dateComponents([.hour, .minute], from: $0); editor.setNumber(at: path, Int64((c.hour ?? 0) * 60 + (c.minute ?? 0))) }),
                    displayedComponents: .hourAndMinute)
                    .labelsHidden()
            } else if condition.attribute == .subfolderDepth || condition.attribute == .subItemCount || (condition.attribute == .other && condition.op != .equals) {
                IntField(value: Int(number)) { editor.setNumber(at: path, Int64($0)) }
            } else if condition.attribute == .colorLabel {
                Picker("Kolor", selection: Binding(get: { Int(number) }, set: { editor.setNumber(at: path, Int64($0)) })) {
                    ForEach(0...7, id: \.self) { Text(FileRuleTitles.colorLabel($0)).tag($0) }
                }
                .labelsHidden()
            } else {
                SizeField(bytes: number) { editor.setNumber(at: path, $0) }
            }
        case .duration(let duration):
            IntField(value: duration.amount) { editor.setDuration(at: path, amount: $0, unit: duration.unit) }
            Picker("Jednostka", selection: Binding(get: { duration.unit }, set: { editor.setDuration(at: path, amount: duration.amount, unit: $0) })) {
                ForEach(RelativeUnit.allCases, id: \.self) { Text(FileRuleTitles.unit($0)).tag($0) }
            }
            .labelsHidden()
        case .location(let lat, let lon, let radius):
            LocationValueEditor(latitude: lat, longitude: lon, radiusMeters: radius) { editor.setLocation(at: path, latitude: $0, longitude: $1, radiusMeters: $2) }
        case .date(let date):
            DatePicker("Data", selection: Binding(get: { date }, set: { editor.setDate(at: path, $0) }), displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
        }
    }
}

/// Pole liczby całkowitej oparte na tekście: każdy znak trafia do modelu (tylko gdy liczba faktycznie się zmieniła), a zmiana wartości
/// w modelu (inny atrybut, przycięcie, usunięty wiersz) odświeża tekst.
struct IntField: View {
    let value: Int
    let onChange: (Int) -> Void
    @State private var text = ""

    var body: some View {
        TextField("0", text: $text)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 70)
            .onAppear { text = String(value) }
            .onChange(of: value) { _, new in if Int(text) != new { text = String(new) } }
            .onChange(of: text) { _, new in
                let digits = new.filter(\.isNumber)
                if digits != new { text = digits }
                if let number = Int(digits), number != value { onChange(number) }
            }
    }
}

/// Rozmiar w jednostkach (B, KB, MB, GB) nad liczbą bajtów w modelu. Jednostka startuje jako największa, która dzieli rozmiar bez reszty,
/// więc samo otwarcie reguły niczego nie zmienia; zmiana jednostki przelicza liczbę z pola.
private struct SizeField: View {
    let bytes: Int64
    let onChange: (Int64) -> Void
    @State private var unit: Int64 = 1

    private static let units: [Int64] = [1_073_741_824, 1_048_576, 1_024, 1]

    var body: some View {
        HStack {
            IntField(value: Int(bytes / unit)) { onChange(Int64($0) * unit) }
            Picker("Jednostka", selection: $unit) {
                Text("B").tag(Int64(1)); Text("KB").tag(Int64(1_024)); Text("MB").tag(Int64(1_048_576)); Text("GB").tag(Int64(1_073_741_824))
            }
            .labelsHidden()
            .frame(width: 70)
            .onAppear { unit = Self.units.first { bytes > 0 && bytes % $0 == 0 } ?? 1 }
            .onChange(of: unit) { old, new in onChange(Int64(bytes / old) * new) }
        }
    }
}

extension FileAttribute {
    var scriptLanguage: ScriptLanguage? {
        switch self {
        case .passesShell: .shell
        case .passesAppleScript: .appleScript
        case .passesJavaScript: .javaScript
        default: nil
        }
    }
}

/// Nazwa wybranego atrybutu Spotlight i przycisk otwierający listę.
private struct SpotlightKeyButton: View {
    let editor: FileRuleEditorModel
    let path: [Int]
    let key: String
    @State private var picking = false

    var body: some View {
        Button { picking = true } label: { Text(key.isEmpty ? L("Wybierz atrybut…") : key).lineLimit(1) }
            .help("Atrybut Spotlight (kMDItem…) czytany z indeksu")
            .sheet(isPresented: $picking) {
                SpotlightPickerView(select: { editor.setKey(at: path, $0.key) }, close: { picking = false })
            }
    }
}

/// Skrypt będący warunkiem: edycja w arkuszu z podświetleniem składni.
private struct ConditionScriptButton: View {
    let language: ScriptLanguage
    let text: String
    let onChange: (String) -> Void
    @State private var editing = false

    var body: some View {
        Button { editing = true } label: { Label("Skrypt…", systemImage: "chevron.left.forwardslash.chevron.right") }
            .help("Plik przechodzi, gdy skrypt kończy się kodem 0. Skrypt dostaje ścieżkę pliku jako argument 1; nie jest uruchamiany w podglądzie ani w teście reguły.")
            .sheet(isPresented: $editing) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Skrypt warunku").font(.title3.bold())
                    CodeEditor(text: Binding(get: { text }, set: onChange), language: language).frame(minHeight: 220)
                    Text("Warunek jest spełniony, gdy skrypt kończy się kodem 0 (limit 10 s). Plik jest argumentem 1; środowisko: AUTOMATE_FILE, AUTOMATE_FOLDER, AUTOMATE_RULE. W podglądzie i teście reguły skrypt się nie uruchamia (warunek jest „nieznany”).")
                        .font(.caption).foregroundStyle(.secondary)
                    HStack { Spacer(); Button("Gotowe") { editing = false }.buttonStyle(.themedPrimary) }
                }
                .padding(20)
                .frame(width: 560, height: 400)
                .themedSheet()
            }
    }
}

/// Punkt i promień dla warunku „miejsce zrobienia zdjęcia”: współrzędne wpisane albo wskazane na mapie (kafelki pobiera system; bez sieci
/// współrzędne nadal można wpisać). Przecinek i kropka są równoważne.
private struct LocationValueEditor: View {
    let latitude: Double
    let longitude: Double
    let radiusMeters: Double
    let onChange: (Double, Double, Double) -> Void
    @State private var latText = ""
    @State private var lonText = ""
    @State private var showMap = false

    private static func parse(_ text: String) -> Double? { Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) }

    var body: some View {
        HStack(spacing: 6) {
            TextField("szer.", text: $latText).textFieldStyle(.roundedBorder).frame(width: 82).labelsHidden()
            TextField("dł.", text: $lonText).textFieldStyle(.roundedBorder).frame(width: 82).labelsHidden()
            IntField(value: max(1, Int((radiusMeters / 1000).rounded()))) { onChange(latitude, longitude, Double(max($0, 1)) * 1000) }
            Text("km")
            Button { showMap = true } label: { Image(systemName: "map") }
                .help("Wskaż punkt na mapie").accessibilityLabel("Wskaż punkt na mapie")
        }
        .onAppear { latText = Self.format(latitude); lonText = Self.format(longitude) }
        .onChange(of: latText) { _, new in if let v = Self.parse(new), v != latitude { onChange(v, longitude, radiusMeters) } }
        .onChange(of: lonText) { _, new in if let v = Self.parse(new), v != longitude { onChange(latitude, v, radiusMeters) } }
        .sheet(isPresented: $showMap) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Punkt i promień").font(.title3.bold())
                LocationMapPicker(latitude: latitude, longitude: longitude, radiusMeters: radiusMeters) { lat, lon in
                    latText = Self.format(lat); lonText = Self.format(lon)
                    onChange(lat, lon, radiusMeters)
                }
                Text("Kliknij mapę, żeby ustawić środek; okrąg pokazuje promień. Współrzędne zdjęć są czytane z EXIF i porównywane lokalnie.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack { Spacer(); Button("Gotowe") { showMap = false }.buttonStyle(.themedPrimary) }
            }
            .padding(20).frame(width: 640, height: 480).themedSheet()
        }
    }

    private static func format(_ value: Double) -> String { String(format: "%.5f", value) }
}
