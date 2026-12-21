import AutoMateCore
import AppKit
import AutoMateApp
import AutoMateFiles
import Observation
import SwiftUI

/// Stan widoków sekcji „Pliki” współdzielony przez kolumnę boczną i szczegóły (jedno `NavigationSplitView` w oknie głównym).
@MainActor @Observable
final class FilesUIState {
    let history: FileHistoryModel
    var libraryImport: HazelLibraryImportModel?
    var ruleTest: FilePreviewModel?
    var ruleTestName = ""
    var statusModel: FileStatusModel?
    var searchText = ""
    var isPaused: Bool
    let service: any FileRulesServing
    /// Zwinięte foldery (reszta jest rozwinięta); zapamiętywane między uruchomieniami.
    private(set) var collapsed: Set<UUID>

    private static let collapsedKey = "filesCollapsedFolders"

    init(service: any FileRulesServing) {
        self.service = service
        isPaused = service.isFilesPaused
        history = FileHistoryModel(service: service)
        collapsed = Set((UserDefaults.standard.stringArray(forKey: Self.collapsedKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    /// Zwinięte grupy (po nazwie); zapamiętywane tak jak zwinięte foldery.
    private(set) var collapsedGroups: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "filesCollapsedGroups") ?? [])

    func isGroupExpanded(_ name: String) -> Bool { !collapsedGroups.contains(name) }

    func setGroupExpanded(_ name: String, _ expanded: Bool) {
        if expanded { collapsedGroups.remove(name) } else { collapsedGroups.insert(name) }
        UserDefaults.standard.set(Array(collapsedGroups), forKey: "filesCollapsedGroups")
    }

    func isExpanded(_ id: UUID) -> Bool { !collapsed.contains(id) }

    func setExpanded(_ id: UUID, _ expanded: Bool) {
        if expanded { collapsed.remove(id) } else { collapsed.insert(id) }
        UserDefaults.standard.set(collapsed.map(\.uuidString), forKey: Self.collapsedKey)
    }
}

/// Kolumna boczna sekcji „Pliki”: foldery i reguły oraz dolny pasek (ten sam układ co w „Wyzwalacze”).
struct FilesSidebar: View {
    let model: FileRulesModel
    let ui: FilesUIState
    let openSettings: () -> Void

    private var route: Binding<FileRulesRoute?> {
        Binding(get: { model.route == .none ? nil : model.route }, set: { model.select($0 ?? .none) })
    }

    var body: some View {
        @Bindable var ui = ui
        VStack(spacing: 0) {
            SearchField(prompt: L("Szukaj folderów i reguł"), text: $ui.searchText)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            banners
            List(selection: route) {
                ForEach(groups, id: \.title) { group in
                    Section {
                        if group.title == nil || ui.isGroupExpanded(group.title ?? "") {
                            ForEach(group.folders) { folder in folderBlock(folder) }
                            if group.folders.isEmpty, group.title != nil {
                                Text("Pusta grupa: przenieś tu folder z jego menu.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        if let title = group.title { groupHeader(title) }
                    }
                }
                if model.set.folders.isEmpty {
                    Text("Nie ma jeszcze żadnego folderu.").font(.callout).foregroundStyle(.secondary)
                }
            }
            .listStyle(.sidebar)
            SidebarFooter {
                Button { FilesActions.addFolder(model) } label: { Label("Dodaj folder", systemImage: "folder.badge.plus") }
            } trailing: {
                SidebarIconButton(systemImage: "square.and.arrow.down.on.square", help: L("Importuj całą bibliotekę Hazela (foldery odnajdywane automatycznie)")) {
                    ui.libraryImport = HazelLibraryImportModel()
                }
                SidebarIconButton(systemImage: "clock.arrow.circlepath", help: L("Historia akcji i cofanie")) { model.select(.history) }
                SidebarIconButton(systemImage: "gearshape", help: L("Ustawienia"), action: openSettings)
            }
        }
    }

    /// Foldery bez grupy na górze, potem grupy w kolejności pierwszego użycia.
    private var groups: [(title: String?, folders: [WatchedFolder])] {
        let visible = model.set.folders.filter { matches($0) }
        let ungrouped = visible.filter { $0.group == nil }
        var out: [(title: String?, folders: [WatchedFolder])] = ungrouped.isEmpty ? [] : [(nil, ungrouped)]
        for name in model.groupNames {
            let inGroup = visible.filter { $0.group == name }
            // przy szukaniu puste grupy znikają; poza nim widać je zawsze (można do nich przenosić foldery)
            if !inGroup.isEmpty || query.isEmpty { out.append((name, inGroup)) }
        }
        return out
    }

    private func displayName(_ folder: WatchedFolder) -> String { model.displayName(of: folder) }

    @ViewBuilder private func folderBlock(_ folder: WatchedFolder) -> some View {
        DisclosureGroup(isExpanded: Binding(get: { ui.isExpanded(folder.id) }, set: { ui.setExpanded(folder.id, $0) })) {
            ForEach(visibleRules(of: folder)) { rule in
                RuleRow(rule: rule)
                    .tag(FileRulesRoute.rule(folder: folder.id, rule: rule.id))
                    .contextMenu { ruleMenu(rule, in: folder) }
            }
            .onMove { source, destination in
                guard let from = source.first else { return }
                Task { await model.moveRule(from: from, to: destination > from ? destination - 1 : destination, in: folder.id) }
            }
        } label: {
            FolderRow(folder: folder, title: displayName(folder), status: model.statusText(for: folder.id))
                .tag(FileRulesRoute.folder(folder.id))
                .contextMenu { folderMenu(folder) }
        }
    }

    private func groupHeader(_ title: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: ui.isGroupExpanded(title) ? "chevron.down" : "chevron.right").font(.caption2.weight(.bold)).frame(width: 12)
            Text(title.uppercased()).font(.caption.weight(.semibold))
            Spacer()
        }
        .foregroundStyle(.secondary)
        .contentShape(.rect)
        .onTapGesture { ui.setGroupExpanded(title, !ui.isGroupExpanded(title)) }
        .contextMenu {
            Button("Zmień nazwę grupy…") { FilesActions.renameGroup(title, model) }
            Button("Przesuń wyżej") { Task { await model.moveGroup(title, by: -1) } }.disabled(model.groupNames.first == title)
            Button("Przesuń niżej") { Task { await model.moveGroup(title, by: 1) } }.disabled(model.groupNames.last == title)
            Divider()
            Button("Usuń grupę (foldery zostają)…", role: .destructive) { FilesActions.deleteGroup(title, model) }
        }
    }

    @ViewBuilder private func folderMenu(_ folder: WatchedFolder) -> some View {
        Menu("Przenieś do grupy") {
            Button("Bez grupy") { Task { await model.setFolderGroup(folder.id, "") } }.disabled(folder.group == nil)
            ForEach(model.groupNames, id: \.self) { name in
                Button(name) { Task { await model.setFolderGroup(folder.id, name) } }.disabled(folder.group == name)
            }
            Divider()
            Button("Nowa grupa…") { FilesActions.newGroup(model, moving: folder.id) }
        }
        Button(folder.enabled ? "Wyłącz folder" : "Włącz folder") { Task { await model.setFolderEnabled(folder.id, !folder.enabled) } }
        Button("Usuń folder z listy…", role: .destructive) { FilesActions.removeFolder(folder, model) }
    }

    private var query: String { ui.searchText.trimmingCharacters(in: .whitespaces) }

    private func matches(_ folder: WatchedFolder) -> Bool {
        query.isEmpty || folder.path.localizedCaseInsensitiveContains(query) || (folder.group?.localizedCaseInsensitiveContains(query) ?? false)
            || folder.rules.contains { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// Przy szukaniu: wszystkie reguły folderu, gdy pasuje folder lub grupa, inaczej tylko pasujące reguły.
    private func visibleRules(of folder: WatchedFolder) -> [FileRule] {
        guard !query.isEmpty, !folder.path.localizedCaseInsensitiveContains(query), !(folder.group?.localizedCaseInsensitiveContains(query) ?? false) else { return folder.rules }
        return folder.rules.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    @ViewBuilder private var banners: some View {
        if let error = model.loadError ?? model.saveError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private func ruleMenu(_ rule: FileRule, in folder: WatchedFolder) -> some View {
        Button(rule.enabled ? "Wyłącz" : "Włącz") { Task { await model.setRuleEnabled(rule.id, !rule.enabled, in: folder.id) } }
        Button("Duplikuj") { Task { await model.duplicateRule(rule.id, in: folder.id) } }
        Button("Przesuń wyżej") { Task { await model.moveRule(rule.id, by: -1, in: folder.id) } }
            .disabled(folder.rules.first?.id == rule.id)
        Button("Przesuń niżej") { Task { await model.moveRule(rule.id, by: 1, in: folder.id) } }
            .disabled(folder.rules.last?.id == rule.id)
        Menu("Kopiuj do folderu") {
            ForEach(model.set.folders.filter { $0.id != folder.id }) { other in
                Button(other.path) { Task { await model.copyRule(rule.id, from: folder.id, to: other.id) } }
            }
        }
        Divider()
        Button("Usuń regułę…", role: .destructive) { FilesActions.deleteRule(rule, in: folder.id, model) }
    }
}

enum FilesActions {
    /// Folder, którego dotyczy bieżące zaznaczenie (folder albo reguła w nim).
    @MainActor static func selectedFolderID(_ model: FileRulesModel) -> UUID? {
        switch model.route {
        case .folder(let id): id
        case .rule(let id, _): id
        default: nil
        }
    }

    @MainActor static func newRule(_ model: FileRulesModel) {
        guard let id = selectedFolderID(model) else { return }
        model.select(.rule(folder: id, rule: UUID()))
    }

    @MainActor static func testRule(_ model: FileRulesModel, _ ui: FilesUIState, service: any FileRulesServing) {
        guard case .rule(let folderID, let ruleID) = model.route, let folder = model.folder(folderID) else { return }
        // Test tego, co jest w formularzu (także niezapisanej albo nowej reguły); szkic z błędami — zapisana wersja.
        let draft = model.editor.flatMap { $0.errors.isEmpty ? $0.result() : nil }
        guard let rule = draft ?? folder.rules.first(where: { $0.id == ruleID }) else { return }
        ui.ruleTestName = rule.name
        ui.ruleTest = FilePreviewModel(folder: folder, service: service, rule: rule, currentFolder: { [model] in model.folder(folderID) })
    }

    // MARK: - Usuwanie (zawsze z potwierdzeniem, jak w wyzwalaczach)

    @MainActor static func deleteRule(_ rule: FileRule, in folderID: UUID, _ model: FileRulesModel) {
        guard confirmDeletion(L("Usunąć regułę „\(rule.name)”?"), L("Tej operacji nie można cofnąć.")) else { return }
        Task { await model.deleteRule(rule.id, in: folderID) }
    }

    @MainActor static func removeFolder(_ folder: WatchedFolder, _ model: FileRulesModel) {
        let name = (folder.path as NSString).lastPathComponent
        guard confirmDeletion(L("Usunąć folder „\(name)” z listy?"),
                              L("Jego reguły (\(folder.rules.count)) zostaną usunięte. Pliki w folderze zostają nietknięte.")) else { return }
        Task { await model.removeFolder(folder.id) }
    }

    @MainActor static func deleteGroup(_ title: String, _ model: FileRulesModel) {
        guard confirmDeletion(L("Usunąć grupę „\(title)”?"), L("Foldery z tej grupy zostają, tylko bez grupy.")) else { return }
        Task { await model.deleteGroup(title) }
    }

    @MainActor private static func confirmDeletion(_ title: String, _ message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        let delete = alert.addButton(withTitle: L("Usuń"))
        delete.hasDestructiveAction = true
        alert.addButton(withTitle: L("Anuluj"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    @MainActor static func showStatus(_ ui: FilesUIState) { ui.statusModel = FileStatusModel(service: ui.service) }

    @MainActor static func togglePause(_ ui: FilesUIState) {
        ui.isPaused.toggle()
        let paused = ui.isPaused, service = ui.service
        Task { await service.setFilesPaused(paused) }
    }

    /// Nowa grupa (jak „New Group” w Hazelu); gdy podano folder, trafia do niej od razu.
    @MainActor static func newGroup(_ model: FileRulesModel, moving folderID: UUID? = nil) {
        guard let name = promptText(title: "Nowa grupa", message: L("Nazwa grupy folderów (np. Praca, Zdjęcia)."), initial: "", button: L("Utwórz")) else { return }
        Task {
            await model.addGroup(name)
            if let folderID { await model.setFolderGroup(folderID, name) }
        }
    }

    @MainActor static func renameGroup(_ old: String, _ model: FileRulesModel) {
        guard let name = promptText(title: L("Zmień nazwę grupy"), message: L("Nowa nazwa grupy „\(old)”."), initial: old, button: L("Zmień")) else { return }
        Task { await model.renameGroup(old, to: name) }
    }

    @MainActor private static func promptText(title: String, message: String, initial: String, button: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        alert.accessoryView = field
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: L("Anuluj"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    @MainActor static func addFolder(_ model: FileRulesModel) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Dodaj")
        panel.message = L("Wybierz folder, który autoMate ma obserwować. Nowy folder zaczyna w trybie podglądu: nic nie zmieni.")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.addFolder(path: url.path) }
    }
}

/// Szczegóły sekcji „Pliki” (prawa kolumna okna głównego).
struct FilesDetail: View {
    let model: FileRulesModel
    let service: any FileRulesServing
    let ui: FilesUIState

    var body: some View {
        switch model.route {
        case .none:
            ContentUnavailableView {
                Label("Reguły plikowe", systemImage: "folder.badge.gearshape")
            } description: {
                Text("Wybierz folder albo regułę, albo dodaj folder do obserwowania.")
            } actions: {
                Button("Dodaj folder…") { FilesActions.addFolder(model) }.buttonStyle(.themedPrimary)
            }
        case .folder(let id):
            if let folder = model.folder(id) {
                FolderDetailView(model: model, service: service, folder: folder).id(id)
            }
        case .rule(let folderID, _):
            if let editor = model.editor { RuleEditorScreen(model: model, editor: editor, folderID: folderID).id(ObjectIdentifier(editor)) }
        case .history:
            FileHistoryView(model: ui.history)
        }
    }
}

/// Alerty, arkusz importu i odświeżanie statusów dla całej sekcji „Pliki” (podpinane raz do okna głównego).
struct FilesChrome: ViewModifier {
    let model: FileRulesModel
    let ui: FilesUIState

    func body(content: Content) -> some View {
        @Bindable var ui = ui
        content
            .task { await model.refreshStatuses() }
            .alert("Odrzucić niezapisane zmiany reguły?", isPresented: Binding(get: { model.pendingRoute != nil }, set: { if !$0 { model.keepEditing() } })) {
                Button("Odrzuć", role: .destructive) { model.discardAndContinue() }
                Button("Wróć do edycji", role: .cancel) { model.keepEditing() }
            } message: {
                Text("Formularz reguły ma zmiany, których nie zapisano.")
            }
            .sheet(item: $ui.ruleTest) { test in
                RuleTestView(model: test, ruleName: ui.ruleTestName) { ui.ruleTest = nil }
            }
            .sheet(item: $ui.statusModel) { current in
                FileStatusView(status: current, files: model) { ui.statusModel = nil }
            }
            .sheet(item: $ui.libraryImport) { current in
                HazelLibraryImportView(importModel: current, files: model) { ui.libraryImport = nil }
            }
    }
}

private struct FolderRow: View {
    let folder: WatchedFolder
    let title: String
    let status: String?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: status == nil ? "folder.fill" : "externaldrive.badge.exclamationmark")
                .foregroundStyle(status == nil ? Color.accentColor : .orange)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.headline).lineLimit(1).truncationMode(.middle)
                    .help((folder.path as NSString).abbreviatingWithTildeInPath)
                if let status { Text(status).font(.caption).foregroundStyle(.orange) }
            }
            Spacer()
            if folder.previewOnly { Pill(text: L("podgląd"), tint: .blue) }
            if !folder.enabled { Pill(text: L("wyłączony")) }
        }
    }
}

private struct RuleRow: View {
    let rule: FileRule

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: rule.isBlocked ? "lock.fill" : (rule.enabled ? "bolt.fill" : "bolt.slash"))
                .foregroundStyle(rule.isBlocked ? .orange : (rule.enabled ? Color.green : .secondary))
                .frame(width: 16)
            Text(rule.name).lineLimit(1)
            Spacer()
            if rule.continueMatching { Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary).help("Przekazuje plik do następnej reguły") }
            if !rule.enabled, rule.needsImportFix { Pill(text: L("do poprawki"), tint: .orange) }
        }
        .foregroundStyle(rule.enabled ? Color.primary : Color.secondary)
        .padding(.leading, 12)
    }
}
