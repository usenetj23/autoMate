import AutoMateCore
import AutoMateFiles
import AutoMateAI
import SwiftUI

/// Jedna akcja reguły z polami właściwymi dla jej rodzaju.
struct ActionRow: View {
    let editor: FileRuleEditorModel
    let index: Int
    let action: FileAction

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Self.title(action)).font(.headline)
                Spacer()
                Button { editor.moveAction(from: index, to: index - 1) } label: { Image(systemName: "arrow.up") }
                    .disabled(index == 0)
                    .accessibilityLabel("Przesuń akcję w górę")
                Button { editor.moveAction(from: index, to: index + 1) } label: { Image(systemName: "arrow.down") }
                    .disabled(index >= editor.draft.actions.count - 1)
                    .accessibilityLabel("Przesuń akcję w dół")
                Button { editor.removeAction(at: index) } label: { Image(systemName: "minus.circle") }.accessibilityLabel("Usuń akcję")
            }
            .buttonStyle(.borderless)
            fields
        }
        .disabled(editor.isReadOnly)
    }

    @ViewBuilder private var fields: some View {
        switch action {
        case .move(let destination, let conflict, let options):
            PathPatternFields(label: L("Folder docelowy"), raw: destination.raw, conflict: conflict, options: options) {
                editor.replaceAction(at: index, .move(destination: FilePattern($0), conflict: $1, options: $2 ?? PlacementOptions()))
            }
        case .copy(let destination, let conflict, let options):
            PathPatternFields(label: L("Folder docelowy"), raw: destination.raw, conflict: conflict, options: options) {
                editor.replaceAction(at: index, .copy(destination: FilePattern($0), conflict: $1, options: $2 ?? PlacementOptions()))
            }
        case .rename(let pattern, let conflict):
            PathPatternFields(label: L("Nowa nazwa"), raw: pattern.raw, conflict: conflict, options: nil) { path, policy, _ in editor.replaceAction(at: index, .rename(pattern: FilePattern(path), conflict: policy)) }
        case .trash:
            Text("Plik trafia do Kosza (da się go stamtąd odzyskać).").font(.caption).foregroundStyle(.secondary)
        case .deleteFromTrash:
            Label("Nieodwracalne. Działa tylko na elementach, które już leżą w Koszu (reguła w folderze ~/.Trash); poza Koszem akcja jest blokowana.", systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
        case .setColorLabel(let label):
            Picker("Kolor", selection: Binding(get: { label.number }, set: { editor.replaceAction(at: index, .setColorLabel(ColorLabel($0))) })) {
                ForEach(0...7, id: \.self) { Text(FileRuleTitles.colorLabel($0)).tag($0) }
            }
        case .addTags(let tags):
            TagsField(tags: tags) { editor.replaceAction(at: index, .addTags($0)) }
        case .removeTags(let tags):
            TagsField(tags: tags) { editor.replaceAction(at: index, .removeTags($0)) }
        case .unarchive(let destination):
            TextField("Folder docelowy (puste: obok archiwum)", text: Binding(
                get: { destination?.raw ?? "" }, set: { editor.replaceAction(at: index, .unarchive(destination: $0.isEmpty ? nil : FilePattern($0))) }))
        case .open(let target, let front):
            OpenFields(target: target, bringToFront: front) { editor.replaceAction(at: index, .open($0, bringToFront: $1)) }
        case .runShortcut(let name):
            ShortcutChoice(name: name) { editor.replaceAction(at: index, .runShortcut(name: $0)) }
            Text("Plik trafia do Skrótu jako wejście. Skrót musi istnieć w aplikacji Skróty.").font(.caption).foregroundStyle(.secondary)
        case .runScript(let script):
            ScriptFields(script: script, note: editor.draft.note) { editor.replaceAction(at: index, .runScript($0)) }
        case .sortIntoSubfolder(let pattern):
            PatternField(L("Podfolder (względem folderu pliku)"), text: Binding(get: { pattern.raw }, set: { editor.replaceAction(at: index, .sortIntoSubfolder(FilePattern($0))) }))
            Text("Plik trafia do podfolderu obok siebie, np. {extension} albo {year}/{month}. Brakujące foldery powstają, a przy kolizji nazwy dostaje numer.")
                .font(.caption).foregroundStyle(.secondary)
        case .system(let system):
            SystemActionFields(system: system) { editor.replaceAction(at: index, .system($0)) }
        case .importToPhotos(let album):
            Toggle("Do albumu", isOn: Binding(get: { album != nil }, set: { editor.replaceAction(at: index, .importToPhotos(album: $0 ? "Imported" : nil)) }))
            if let album {
                TextField("Nazwa albumu", text: Binding(get: { album }, set: { editor.replaceAction(at: index, .importToPhotos(album: $0)) }))
            }
            Text("Plik zostaje na miejscu (do usunięcia dodaj osobną akcję). Wymaga zgody na Zdjęcia.").font(.caption).foregroundStyle(.secondary)
        }
    }

    static func title(_ action: FileAction) -> String {
        FileRuleEditorModel.kindID(of: action).flatMap { id in FileRuleEditorModel.actionKinds.first { $0.id == id }?.title } ?? action.kindName
    }
}

private struct PathPatternFields: View {
    let label: String
    let raw: String
    let conflict: ConflictPolicy
    /// `nil` dla akcji bez opcji umieszczenia (zmiana nazwy).
    let options: PlacementOptions?
    let onChange: (String, ConflictPolicy, PlacementOptions?) -> Void
    @State private var showOptions = false

    var body: some View {
        PatternField(label, text: Binding(get: { raw }, set: { onChange($0, conflict, options) }))
        HStack {
            Picker("Gdy taka nazwa już jest", selection: Binding(get: { conflict }, set: { onChange(raw, $0, options) })) {
                ForEach(ConflictPolicy.allCases, id: \.self) { Text(FileRuleTitles.conflict($0)).tag($0) }
            }
            if let options {
                Button { showOptions.toggle() } label: { Label("Opcje", systemImage: "ellipsis.circle") }
                    .controlSize(.small)
                    .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Toggle("Wyrzuć nowy plik, jeśli w celu jest identyczny (duplikat)", isOn: Binding(
                                get: { options.throwAwayDuplicate }, set: { var o = options; o.throwAwayDuplicate = $0; onChange(raw, conflict, o) }))
                            Toggle("Zachowaj folder nadrzędny pliku w celu", isOn: Binding(
                                get: { options.keepParentFolder }, set: { var o = options; o.keepParentFolder = $0; onChange(raw, conflict, o) }))
                            Toggle("Zachowaj całą ścieżkę względem obserwowanego folderu", isOn: Binding(
                                get: { options.keepRelativePath }, set: { var o = options; o.keepRelativePath = $0; onChange(raw, conflict, o) }))
                            Text("Wyrzucone pliki trafiają do Kosza (da się je odzyskać). „Zastąp” też odkłada stary plik do Kosza, nic nie jest nadpisywane w miejscu.")
                                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: 320, alignment: .leading)
                        }
                        .padding(14)
                        .themedSheet()
                    }
            }
        }
        Text("Tokeny: {name} {extension} {fileName} {counter} {year} {month} {day} oraz z prefiksem {added.year}, {modified.month}, {now.day}…")
            .font(.caption2).foregroundStyle(.secondary)
    }
}

private struct TagsField: View {
    let tags: [String]
    let onChange: ([String]) -> Void

    var body: some View {
        TextField("Tagi oddzielone przecinkami", text: Binding(
            get: { tags.joined(separator: ", ") },
            set: { onChange($0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }) }))
    }
}

/// Lista zainstalowanych aplikacji i Skrótów (ładowana raz na widok) do wyboru zamiast wpisywania identyfikatorów i nazw.
private enum Choices {
    static func applications() async -> [(id: String, name: String)] {
        await LiveSystemCatalog().applications().map { ($0.id, $0.name) }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func shortcuts() async -> [String] {
        ((try? await LiveSystemCatalog().shortcuts()) ?? []).map(\.name).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

private struct OpenFields: View {
    let target: OpenTarget
    let bringToFront: Bool
    let onChange: (OpenTarget, Bool) -> Void
    @State private var apps: [(id: String, name: String)] = []
    @State private var showOptions = false

    private var selection: String {
        if case .bundleIdentifier(let id) = target { return id }
        return ""
    }

    var body: some View {
        HStack {
            Picker("Otwórz w aplikacji", selection: Binding(get: { selection }, set: { onChange($0.isEmpty ? .defaultApp : .bundleIdentifier($0), bringToFront) })) {
                Text("Aplikacja domyślna").tag("")
                ForEach(apps, id: \.id) { Text($0.name).tag($0.id) }
                // aplikacja z reguły, której nie ma na liście (np. odinstalowana): nie wolno jej po cichu podmienić
                if !selection.isEmpty, !apps.contains(where: { $0.id == selection }) { Text("\(selection) (nie znaleziono)").tag(selection) }
            }
            Button { showOptions.toggle() } label: { Label("Opcje", systemImage: "ellipsis.circle") }
                .controlSize(.small)
                .popover(isPresented: $showOptions, arrowEdge: .bottom) {
                    Toggle("Na pierwszy plan", isOn: Binding(get: { bringToFront }, set: { onChange(target, $0) }))
                        .padding(14)
                        .themedSheet()
                }
        }
        .task { apps = await Choices.applications() }
    }
}

private struct ShortcutChoice: View {
    let name: String
    let onChange: (String) -> Void
    @State private var names: [String] = []

    var body: some View {
        Picker("Skrót", selection: Binding(get: { name }, set: onChange)) {
            if name.isEmpty || !names.contains(name) { Text(name.isEmpty ? "Wybierz Skrót…" : "\(name) (nie znaleziono)").tag(name) }
            ForEach(names, id: \.self) { Text($0).tag($0) }
        }
        .task { names = await Choices.shortcuts() }
    }
}

private struct ScriptFields: View {
    let script: ScriptAction
    var note: String? = nil
    let onChange: (ScriptAction) -> Void
    @State private var generating = false
    @State private var fixing = false

    var body: some View {
        Picker("Język", selection: Binding(get: { script.language }, set: { var s = script; s.language = $0; onChange(s) })) {
            ForEach(ScriptLanguage.allCases, id: \.self) { Text(FileRuleTitles.language($0)).tag($0) }
        }
        if script.language == .shell {
            Picker("Powłoka", selection: Binding(get: { script.shell }, set: { var s = script; s.shell = $0; onChange(s) })) {
                ForEach(ScriptAction.allowedShells, id: \.self) { Text($0).tag($0) }
            }
        }
        Picker("Źródło", selection: Binding(get: { isInline }, set: { inline in
            var s = script
            s.body = inline ? .inline("") : .file("~/")
            onChange(s)
        })) {
            Text("Wpisany tutaj").tag(true)
            Text("Plik").tag(false)
        }
        switch script.body {
        case .inline(let text):
            CodeEditor(text: Binding(get: { text }, set: { var s = script; s.body = .inline($0); onChange(s) }), language: script.language)
                .frame(minHeight: 110)
            HStack {
                Button("Napisz z opisu (AI)…") { generating = true }
                    .controlSize(.small)
                    .sheet(isPresented: $generating) {
                        ScriptGeneratorView(language: script.language, insert: { var s = script; s.body = .inline($0); onChange(s) }, close: { generating = false })
                    }
                if case .inline(let text) = script.body, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Popraw skrypt (AI)…") { fixing = true }
                        .controlSize(.small)
                        .help("Model dostosuje istniejący skrypt do autoMate (np. napisany pod Hazela); dostaniesz propozycję do obejrzenia")
                        .sheet(isPresented: $fixing) {
                            ScriptGeneratorView(language: script.language, existing: text, note: note,
                                                insert: { var s = script; s.body = .inline($0); onChange(s) }, close: { fixing = false })
                        }
                }
            }
            if case .inline(let text) = script.body, text.contains("hazelProcessFile") {
                Label("Skrypt napisany pod Hazela (hazelProcessFile): w autoMate plik jest argumentem `on run argv`. Użyj „Popraw skrypt (AI)”.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
        case .file(let path):
            TextField("Ścieżka pliku skryptu", text: Binding(get: { path }, set: { var s = script; s.body = .file($0); onChange(s) }))
        }
        Text("Plik trafia do skryptu jako argument 1 (`$1`), a środowisko ma AUTOMATE_FILE, AUTOMATE_FOLDER i AUTOMATE_RULE. Limit czasu 2 minuty.")
            .font(.caption2).foregroundStyle(.secondary)
    }

    private var isInline: Bool {
        if case .inline = script.body { return true }
        return false
    }
}

private struct SystemActionFields: View {
    let system: SystemAction
    let onChange: (SystemAction) -> Void

    var body: some View {
        switch system {
        case .addComment(let text):
            TextField("Komentarz Findera", text: Binding(get: { text }, set: { onChange(.addComment($0)) }))
            note(L("Zastępuje poprzedni komentarz pliku."))
        case .setExtensionHidden(let hidden):
            Picker("Rozszerzenie", selection: Binding(get: { hidden }, set: { onChange(.setExtensionHidden($0)) })) {
                Text("ukryj w Finderze").tag(true); Text("pokaż w Finderze").tag(false)
            }
        case .setLocked(let locked):
            Picker("Blokada", selection: Binding(get: { locked }, set: { onChange(.setLocked($0)) })) {
                Text("zablokuj plik").tag(true); Text("odblokuj plik").tag(false)
            }
            note(L("Zablokowany plik nie przyjmie kolejnych akcji, które go zmieniają."))
        case .archive:
            note(L("Tworzy <nazwa>.zip obok pliku (przy kolizji z numerem). Oryginał zostaje; do jego usunięcia dodaj osobną akcję."))
        case .showInFinder:
            note(L("Pokazuje plik w Finderze."))
        case .makeAlias(let destination):
            PatternField(L("Folder docelowy aliasu (puste = obok pliku)"), text: Binding(get: { destination?.raw ?? "" }, set: { onChange(.makeAlias(destination: $0.isEmpty ? nil : FilePattern($0))) }))
        case .importToMusic:
            note(L("Dodaje plik do biblioteki Muzyka (wymaga zgody Automatyzacji). Oryginał zostaje."))
        case .importToTV:
            note(L("Dodaje plik do biblioteki aplikacji TV (wymaga zgody Automatyzacji). Oryginał zostaje."))
        case .runAutomator(let path):
            PatternField(L("Ścieżka workflow (.workflow)"), text: Binding(get: { path }, set: { onChange(.runAutomator(path: $0)) }))
            note(L("Plik trafia do workflow jako wejście (`automator -i`)."))
        case .pause(let seconds):
            Stepper(value: Binding(get: { seconds }, set: { onChange(.pause(seconds: $0)) }), in: 1...SystemAction.maxPause) { Text("Czekaj \(seconds) s") }
            note(L("Wstrzymuje kolejne akcje tej reguły (najwyżej \(SystemAction.maxPause) s)."))
        case .notify(let title, let body):
            TextField("Tytuł", text: Binding(get: { title }, set: { onChange(.notify(title: $0, body: body)) }))
            TextField("Treść", text: Binding(get: { body }, set: { onChange(.notify(title: title, body: $0)) }))
            note(L("Tokeny: {fileName}, {name}, {extension}, {folder}."))
        case .ignore:
            note(L("Kończy przetwarzanie pliku: kolejne akcje i reguły go nie obejmą."))
        case .syncTo(let destination):
            PatternField(L("Folder docelowy synchronizacji"), text: Binding(get: { destination.raw }, set: { onChange(.syncTo(destination: FilePattern($0))) }))
            note(L("Jednokierunkowo (rsync): kopiuje to, czego brakuje albo co jest nowsze; niczego w celu nie kasuje. Oryginał zostaje."))
        case .upload(let url):
            PatternField(L("Adres docelowy (https://, ftp://, ftps://, sftp://)"), text: Binding(get: { url }, set: { onChange(.upload(url: $0)) }))
            note(L("Plik jest wysyłany poleceniem curl. Login i hasło wpisz w ~/.netrc, nie w adresie: reguły ich nie przechowują. Wysyłka nie działa w podglądzie."))
        case .runRulesOnContents:
            note(L("Dla folderu: uruchamia reguły tego folderu na jego zawartości (najwyżej 3 poziomy w głąb). Dla zwykłego pliku nic nie robi."))
        }
    }

    private func note(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}

/// Pole ze wzorcem, ścieżką albo adresem: stałą szerokość znaków ma tylko wartość, etykieta zostaje zwykłą czcionką.
private struct PatternField: View {
    let label: String
    @Binding var text: String

    init(_ label: String, text: Binding<String>) {
        self.label = label
        _text = text
    }

    var body: some View {
        LabeledContent(label) {
            TextField(label, text: $text).labelsHidden().font(.system(.body, design: .monospaced))
        }
    }
}
