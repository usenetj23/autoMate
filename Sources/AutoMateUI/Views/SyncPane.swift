import AutoMateCore
import AppKit
import AutoMateApp
import SwiftUI

/// Synchronizacja i kopia konfiguracji między Makami przez foldery w chmurze (jak w Intermezzo). Kopia jest automatyczna; cudze zmiany
/// przejmujesz świadomie, bo pliki zawierają skrypty.
struct SyncPane: View {
    @State private var sync = SyncModel.shared
    @State private var enabled = SyncModel.shared.isEnabled
    @State private var deviceName = SyncModel.shared.deviceName

    var body: some View {
        Section {
            Toggle("Synchronizuj i trzymaj kopię w chmurze", isOn: Binding(get: { enabled }, set: { enabled = $0; sync.isEnabled = $0 }))
            Text("Pliki config.yaml, triggers.yaml i file-rules.yaml trafiają do wybranych folderów w chmurze (osobny plik dla każdego Maca). Nowy lub przeinstalowany Mac z tym samym folderem zobaczy je i zaproponuje przejęcie. Zmiany z innego Maca nigdy nie wchodzą same: skrypty i reguły kasujące wymagają Twojego zatwierdzenia.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { sync.syncNow() }                                                         // lista folderów i propozycje są aktualne po wejściu na kartę
        if enabled {
            Section("Gdzie") {
                let clouds = SyncModel.clouds()
                if clouds.isEmpty {
                    Text("Na tym Macu nie ma iCloud Drive ani folderu OneDrive, Dropbox czy Google Drive. Wybierz folder ręcznie.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(clouds, id: \.path) { cloud in
                    Toggle(cloud.title, isOn: Binding(get: { sync.folders.contains(cloud.path) }, set: { sync.setFolder(cloud.path, on: $0) }))
                }
                ForEach(sync.folders.filter { path in !clouds.contains { $0.path == path } }, id: \.self) { path in
                    HStack {
                        Text((path as NSString).abbreviatingWithTildeInPath)
                        Spacer()
                        Button("Usuń") { sync.setFolder(path, on: false) }
                    }
                }
                Button("Dodaj inny folder…", action: pickFolder)
                TextField("Nazwa tego Maca", text: $deviceName, prompt: Text(Host.current().localizedName ?? "Mac"))
                    .onSubmit { sync.deviceName = deviceName }
            }
            Section("Stan") {
                LabeledContent("Ostatnia synchronizacja") {
                    if sync.isSyncing { ProgressView().controlSize(.small) }
                    else if let last = sync.lastSync { Text(last, format: .relative(presentation: .named)) }
                    else { Text("jeszcze nie").foregroundStyle(.secondary) }
                }
                if let error = sync.lastError {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption)
                }
                if sync.peers.isEmpty {
                    Text("Nie widać jeszcze innych Maców w tych folderach.").foregroundStyle(.secondary)
                } else {
                    ForEach(sync.peers) { peer in
                        LabeledContent(peer.name) { Text(peer.writtenAt, format: .relative(presentation: .named)) }
                    }
                }
                Button("Synchronizuj teraz") { sync.syncNow() }.disabled(sync.folders.isEmpty || sync.isSyncing)
            }
            if !sync.knownFolders.isEmpty {
                Section("Foldery reguł plikowych") {
                    ForEach(sync.knownFolders) { folder in
                        Toggle(isOn: Binding(get: { !sync.excludedFolders.contains(folder.id) }, set: { sync.setFolderSynced(folder.id, $0) })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                                Text(folderCaption(folder)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    Text("Wyłączony folder zostaje tylko na tym Macu: nie trafia do chmury, a wersja z innego Maca nie jest przejmowana ani nie zastępuje Twojej. To ustawienie dotyczy tylko tego Maca.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !sync.proposals.isEmpty {
                Section("Zmiany z innych Maców") {
                    ForEach(sync.proposals) { proposal in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(proposal.file.rawValue)
                                Text("z „\(proposal.deviceName)”, \(proposal.changedAt.formatted(.relative(presentation: .named)))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Przejmij…") { confirm(proposal) }
                        }
                    }
                    Text("Przejęcie zastępuje lokalny plik (poprzednia wersja zostaje w pliku .bak). Reguły plikowe z kodem lub kasowaniem wchodzą wyłączone, a nowe foldery w trybie podglądu.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let message = sync.applyMessage { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func folderCaption(_ folder: ConfigSync.KnownFolder) -> String {
        let others = folder.sources.filter { $0 != "ten Mac" }.joined(separator: ", ")
        if sync.excludedFolders.contains(folder.id) { return folder.isLocal ? L("Tylko ten Mac") : L("Nie przejmowany z: \(others)") }
        return folder.isLocal ? (others.isEmpty ? L("Wysyłany do chmury") : L("Synchronizowany z: \(others)")) : L("Tylko u: \(others); zostanie przejęty z plikiem reguł")
    }

    private func confirm(_ proposal: SyncProposal) {
        let alert = NSAlert()
        alert.messageText = L("Przejąć \(proposal.file.rawValue) z „\(proposal.deviceName)”?")
        alert.informativeText = L("Lokalny plik zostanie zastąpiony (kopia: \(proposal.file.rawValue).bak). Plik może zawierać skrypty, więc przejrzyj go wcześniej, jeśli nie ufasz tamtemu Macowi.")
        alert.addButton(withTitle: L("Przejmij"))
        alert.addButton(withTitle: L("Anuluj"))
        if alert.runModal() == .alertFirstButtonReturn { sync.apply(proposal) }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L("Wybierz")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        sync.setFolder(url.path, on: true)
    }
}
