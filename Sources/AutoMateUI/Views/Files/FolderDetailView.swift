import AutoMateCore
import AppKit
import AutoMateApp
import AutoMateFiles
import AutoMateHazelImport
import SwiftUI

/// Ustawienia folderu, lista jego reguł (z kolejnością), podgląd „co by się stało” i „Uruchom teraz”.
struct FolderDetailView: View {
    let model: FileRulesModel
    let service: any FileRulesServing
    let folder: WatchedFolder
    @State private var preview: FilePreviewModel?
    @State private var checks: FolderChecksModel?
    @State private var importReport: [String] = []

    var body: some View {
        Form {
            Section("Folder") {
                LabeledContent("Ścieżka") { Text(folder.path).textSelection(.enabled).lineLimit(2).truncationMode(.middle) }
                if let status = model.statusText(for: folder.id) {
                    Label(status, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    if status.contains(L("Pełny dostęp do dysku")) {
                        Button("Otwórz Ustawienia: Pełny dostęp do dysku") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
                        }
                        Button("Sprawdź ponownie") { Task { await model.refreshStatuses() } }
                    }
                }
                Picker("Grupa", selection: Binding(get: { folder.group ?? "" }, set: { value in Task { await model.setFolderGroup(folder.id, value) } })) {
                    Text("Bez grupy").tag("")
                    ForEach(model.groupNames, id: \.self) { Text($0).tag($0) }
                }
                .infoTip(L("Grupa porządkuje foldery na liście z boku; nie zmienia działania reguł. Nową grupę utworzysz w menu folderu na liście („Nowa grupa…”)."))
                Toggle("Obserwuj ten folder", isOn: Binding(get: { folder.enabled }, set: { value in Task { await model.setFolderEnabled(folder.id, value) } }))
                    .infoTip(L("Wyłączony folder zostaje na liście razem z regułami, ale autoMate nie reaguje na zmiany w nim."))
                Toggle("Tryb podglądu (nic nie zmieniaj, tylko zapisuj, co by się stało)", isOn: Binding(
                    get: { folder.previewOnly }, set: { value in Task { await model.requestPreviewOnly(folder.id, value) } }))
                    .infoTip(L("Bezpieczny start: reguły tylko zapisują w historii, co zrobiłyby z plikiem. Nowy folder zaczyna w tym trybie; wyłączenie wymaga potwierdzenia."))
                Stepper(value: Binding(get: { folder.recursionDepth }, set: { value in Task { await model.setRecursionDepth(folder.id, value) } }), in: 0...8) {
                    Text(folder.recursionDepth == 0 ? "Tylko pliki bezpośrednio w folderze" : "Także podfoldery do \(folder.recursionDepth) poziomów")
                }
                .infoTip(L("Jak głęboko w podfoldery sięgają reguły: 0 to tylko pliki leżące bezpośrednio w folderze, najwyżej 8 poziomów. Ustaw strzałkami."))
            }
            Section {
                ForEach(Array(folder.rules.enumerated()), id: \.element.id) { index, rule in
                    HStack {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).help("Przeciągnij, żeby zmienić kolejność")
                        Button { model.select(.rule(folder: folder.id, rule: rule.id)) } label: {
                            HStack {
                                Text("\(index + 1).").foregroundStyle(.secondary).monospacedDigit()
                                Text(rule.name)
                                Spacer()
                                if rule.isBlocked { Pill(text: L("zablokowana"), tint: .orange) } else if !rule.enabled { Pill(text: L("wyłączona")) }
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        Button { Task { await model.moveRule(rule.id, by: -1, in: folder.id) } } label: { Image(systemName: "arrow.up") }
                            .buttonStyle(.borderless).disabled(index == 0).help("Wyżej: reguły wykonują się od góry")
                            .accessibilityLabel("Przesuń regułę w górę")
                        Button { Task { await model.moveRule(rule.id, by: 1, in: folder.id) } } label: { Image(systemName: "arrow.down") }
                            .buttonStyle(.borderless).disabled(index == folder.rules.count - 1).help("Niżej")
                            .accessibilityLabel("Przesuń regułę w dół")
                    }
                    // przeciąganie myszą (w Form `onMove` nie działa): identyfikator reguły jako tekst, upuszczenie na wierszu zajmuje jego miejsce
                    .draggable(rule.id.uuidString)
                    .dropDestination(for: String.self) { items, _ in
                        guard let raw = items.first, let dragged = UUID(uuidString: raw) else { return false }
                        Task { await model.moveRule(dragged, onto: rule.id, in: folder.id) }
                        return true
                    }
                }
                .onMove { source, destination in
                    guard let from = source.first else { return }
                    Task { await model.moveRule(from: from, to: destination > from ? destination - 1 : destination, in: folder.id) }
                }
                HStack {
                    Button("Nowa reguła") { model.select(.rule(folder: folder.id, rule: UUID())) }
                    Button("Importuj z Hazela…") { importFromHazel() }
                }
            } header: {
                Text("Reguły")
            } footer: {
                Text("\(model.summary(of: folder)). Plik przechodzi przez reguły od góry; pierwsza pasująca działa, chyba że przekazuje go dalej.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                if let checks {
                    HStack {
                        Picker("Wynik", selection: Binding(get: { checks.filter }, set: { checks.filter = $0 })) {
                            Text("Wszystkie").tag(RuleCheckOutcome?.none)
                            ForEach(RuleCheckOutcome.allCases, id: \.self) { Text(FolderChecksView.label($0)).tag(RuleCheckOutcome?.some($0)) }
                        }
                        .fixedSize()
                        .infoTip(L("Pokazuje tylko sprawdzenia z wybranym wynikiem, np. „nieznane”, gdy reguła nie zadziałała, bo warunku nie dało się ocenić."))
                        Spacer(minLength: 8)
                        Button("Odśwież") { Task { await checks.refresh() } }.controlSize(.small)
                        Button("Wyczyść", role: .destructive) { Task { await checks.clear() } }.controlSize(.small)
                    }
                    Text(checks.summary).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    FolderChecksView(model: checks, rows: checks.recent)
                    if checks.hasOlder {
                        Button("Pokaż pełną historię wywołań…") { Task { await checks.openFull() } }.controlSize(.small)
                    }
                }
            } header: {
                Text("Historia wywołań")
            } footer: {
                Text("Każde sprawdzenie reguły na pliku: czy pasowała, czy nie, czy jej warunek nie dał się ocenić. Jeden wiersz na wersję pliku (zmiana pliku daje nowy wiersz); tu widać \(FolderChecksModel.recentCount) najnowszych, resztę w pełnej historii. Najechanie na wiersz pokazuje pełną ścieżkę i powód.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !importReport.isEmpty {
                Section("Wynik importu z Hazela") { ForEach(importReport, id: \.self) { Text($0).font(.callout) } }
            }
            Section("Podgląd i uruchomienie") {
                if let preview { FilePreviewView(model: preview) } else {
                    Button("Pokaż, co by się stało…") { startPreview() }
                }
            }
            Section {
                Button("Usuń folder z listy…", role: .destructive) { FilesActions.removeFolder(folder, model) }
            } footer: {
                Text("Pliki w folderze nie są ruszane, tylko przestaje on być obserwowany.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task(id: folder.id) {
            let model = FolderChecksModel(folderID: folder.id, service: service)
            checks = model
            await model.refresh()
        }
        .sheet(isPresented: Binding(get: { checks?.isShowingFull ?? false }, set: { if !$0, let checks { Task { await checks.closeFull() } } })) {
            if let checks { FullChecksLogView(model: checks) }
        }
        .onChange(of: folder) { _, _ in preview = nil }                       // zmiana folderu (np. wyłączenie podglądu) unieważnia stary podgląd
        .alert(
            "Wyłączyć tryb podglądu?",
            isPresented: Binding(get: { model.pendingExecutionFolder == folder.id }, set: { if !$0 { model.cancelExecution() } })
        ) {
            Button("Wyłącz podgląd", role: .destructive) { let id = folder.id; Task { await model.confirmExecution(id) } }
            Button("Zostaw podgląd", role: .cancel) { model.cancelExecution() }
        } message: {
            Text("Odtąd reguły tego folderu będą naprawdę przenosić, zmieniać i przenosić do Kosza pliki. Najpierw obejrzyj podgląd („Pokaż, co by się stało”).")
        }
    }

    private func startPreview() {
        let id = folder.id
        let created = FilePreviewModel(folder: folder, service: service, currentFolder: { [model] in model.folder(id) })
        preview = created
        Task { await created.refresh() }
    }

    private func importFromHazel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = L("Wybierz plik reguł Hazela (.hazelrules). Reguły zostaną dopisane do tego folderu.")
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        guard var result = try? HazelRules.parse(data) else {
            importReport = [L("To nie jest plik reguł Hazela.")]
            return
        }
        var extra: [String] = []
        if let local = HazelLocalSettings.companion(of: url), let localData = try? Data(contentsOf: local), let settings = try? HazelLocalSettings.parse(localData) {
            result = result.applying(active: settings.active)
            if settings.purgeDuplicates == true { extra.append(L("Hazel odrzucał duplikaty w tym folderze: użyj opcji „Wyrzuć nowy plik, jeśli duplikat” w akcji przenoszenia.")) }
        }
        let folderID = folder.id
        Task {
            let added = await model.importRules(result.rules, into: folderID)
            var lines = [L("Dopisano \(added) z \(result.rules.count) reguł (stan „włączona” jak w Hazelu, o ile folder jest w trybie podglądu). \(result.needsAttention) z nich wymaga poprawki (są wyłączone i zablokowane warunkiem „nigdy”).")] + extra
            lines += result.notes.filter { $0.severity == .blocking }.map { "\($0.rule): \($0.message)" }
            importReport = lines
        }
    }
}
