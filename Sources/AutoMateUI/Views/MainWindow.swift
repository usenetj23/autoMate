import SwiftUI

/// Główne okno: jedna kolumna boczna i jeden obszar szczegółów dla wszystkich sekcji („Wyzwalacze”, „Pliki”), więc przełączanie sekcji nie
/// zmienia układu ani szerokości kolumn.
public struct MainWindow: View {
    @Bindable private var model: MainWindowModel

    public init(model: MainWindowModel) { self.model = model }

    private var filesUI: FilesUIState? { model.filesUI }

    public var body: some View {
        split
            .toolbar {
                if isFiles, let files = model.fileRules, let service = model.fileRulesService, let ui = filesUI {
                    ToolbarItemGroup(placement: .primaryAction) {
                        let folderID = FilesActions.selectedFolderID(files)
                        var isRule: Bool { if case .rule = files.route { true } else { false } }
                        Button { FilesActions.newRule(files) } label: { Label("Nowa reguła", systemImage: "text.badge.plus") }
                            .help("Nowa reguła w zaznaczonym folderze").disabled(folderID == nil)
                        Button { FilesActions.newGroup(files, moving: folderID) } label: { Label("Nowa grupa", systemImage: "rectangle.3.group") }
                            .help("Nowa grupa folderów (jak „New Group” w Hazelu)")
                        Button { FilesActions.testRule(files, ui, service: service) } label: { Label("Testuj regułę", systemImage: "eye") }
                            .help("Podgląd: co zrobi zaznaczona reguła na plikach folderu").disabled(!isRule)
                        Button { FilesActions.showStatus(ui) } label: { Label("Stan reguł", systemImage: "waveform.path.ecg") }
                            .help("Stan folderów i ostatnie akcje")
                        Button { FilesActions.togglePause(ui) } label: {
                            Label(ui.isPaused ? "Wznów reguły" : "Wstrzymaj reguły", systemImage: ui.isPaused ? "play.fill" : "pause.fill")
                        }
                        .help(ui.isPaused ? "Reguły plikowe są wstrzymane: kliknij, żeby wznowić" : "Wstrzymaj reguły plikowe (bez wyłączania reguł)")
                    }
                }
                ToolbarItem(placement: .principal) {
                    if model.fileRules != nil {
                        Picker("Sekcja", selection: Binding(get: { model.section }, set: { model.requestSection($0) })) {
                            ForEach(WindowSection.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 240)
                    }
                }
            }
            .themedWindow()
            .alert("Odrzucić niezapisane zmiany reguły?", isPresented: Binding(get: { model.pendingSection != nil }, set: { if !$0 { model.cancelSectionSwitch() } })) {
                Button("Odrzuć", role: .destructive) { model.confirmSectionSwitch() }
                Button("Wróć do edycji", role: .cancel) { model.cancelSectionSwitch() }
            } message: { Text("Formularz reguły ma zmiany, których nie zapisano.") }
    }

    private var split: some View {
        NavigationSplitView {
            sidebar
                .themedColumn()
                .navigationSplitViewColumnWidth(min: WindowLayout.sidebarMin, ideal: WindowLayout.sidebarIdeal, max: WindowLayout.sidebarMax)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .themedColumn()
        }
        .toolbar(removing: .sidebarToggle)
        .frame(minWidth: WindowLayout.minWidth, minHeight: WindowLayout.minHeight)
        .alert("Odrzucić niezapisane zmiany?", isPresented: isConfirmingDiscard) {
            Button("Odrzuć", role: .destructive) { model.discardAndContinue() }
            Button("Wróć do edycji", role: .cancel) { model.keepEditing() }
        } message: {
            Text("Formularz ma zmiany, których nie zapisano.")
        }
    }

    private var isFiles: Bool { model.section == .files && model.fileRules != nil && model.fileRulesService != nil && filesUI != nil }

    @ViewBuilder private var sidebar: some View {
        if isFiles, let files = model.fileRules, let ui = filesUI {
            FilesSidebar(model: files, ui: ui, openSettings: { model.openSettings() })
                .modifier(FilesChrome(model: files, ui: ui))
        } else {
            TriggerListView(model: model)
        }
    }

    @ViewBuilder private var detail: some View {
        if isFiles, let files = model.fileRules, let service = model.fileRulesService, let ui = filesUI {
            FilesDetail(model: files, service: service, ui: ui)
        } else {
            triggersDetail
        }
    }

    private var isConfirmingDiscard: Binding<Bool> {
        Binding(
            get: { model.pendingRoute != nil },
            set: { if !$0 { model.keepEditing() } })
    }

    @ViewBuilder private var triggersDetail: some View {
        switch model.route {
        case .add:
            AddTriggerView { model.beginAdding(kindID: $0) }
        case .settings:
            SettingsView(model: model.settings, status: model.status, ruleCount: model.ruleNames.count)
        case .trigger:
            if let editor = model.editor {
                TriggerEditorView(window: model, editor: editor)
                    .id(ObjectIdentifier(editor))
            }
        case .none:
            emptyState
        }
    }

    @ViewBuilder private var emptyState: some View {
        if model.list.triggers.isEmpty {
            ContentUnavailableView {
                Label("Nie masz jeszcze wyzwalaczy", systemImage: "bolt.horizontal.circle")
            } description: {
                Text("Wyzwalacz uruchamia wybrany skrót, gdy coś się zmieni: połączy się VPN, zacznie spotkanie, podłączysz zasilacz.")
            } actions: {
                Button("Dodaj wyzwalacz") { model.navigate(to: .add) }
                    .buttonStyle(.themedPrimary)
            }
        } else {
            ContentUnavailableView(
                "Wybierz wyzwalacz", systemImage: "sidebar.left",
                description: Text("Kliknij pozycję na liście, żeby ją zmienić, albo dodaj nową."))
        }
    }
}
