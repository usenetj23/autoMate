import AutoMateCore
import AppKit
import AutoMateFiles
import SwiftUI

/// Arkusz „Importuj całą bibliotekę Hazela”: skanuje, pokazuje co i gdzie wejdzie, pozwala przypisać folder tam, gdzie go nie odnaleziono,
/// i importuje po potwierdzeniu.
struct HazelLibraryImportView: View {
    let importModel: HazelLibraryImportModel
    let files: FileRulesModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import biblioteki Hazela").font(.title3.bold())
            content
            Spacer(minLength: 0)
            HStack {
                Spacer()
                switch importModel.phase {
                case .ready:
                    Button("Anuluj", action: close)
                    Button("Importuj (\(importModel.ready.count))") { Task { await importModel.commit(into: files) } }
                        .buttonStyle(.themedPrimary).disabled(importModel.ready.isEmpty)
                case .done: Button("Zamknij", action: close).buttonStyle(.themedPrimary)
                default: Button("Anuluj", action: close)
                }
            }
        }
        .padding(20)
        .frame(width: 620, height: 560)
        .themedSheet()
        .task { await importModel.scan() }
    }

    @ViewBuilder private var content: some View {
        switch importModel.phase {
        case .idle, .scanning:
            HStack { ProgressView(); Text("Szukam folderów dla reguł Hazela…") }
        case .importing:
            HStack { ProgressView(); Text("Importuję…") }
        case .done(let lines):
            ForEach(lines, id: \.self) { Text($0) }
        case .ready:
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if !importModel.candidates.isEmpty {
                        header(L("Foldery do importu"))
                        ForEach(importModel.candidates) { item in readyRow(item) }
                    }
                    if !importModel.unresolved.isEmpty {
                        header(L("Nie odnaleziono folderu: wskaż go ręcznie"))
                        ForEach(importModel.unresolved) { item in unresolvedRow(item) }
                    }
                    if !importModel.broken.isEmpty {
                        header(L("Nie do odczytu"))
                        ForEach(importModel.broken) { item in
                            Text("\(item.fileName): \(item.error ?? "")").font(.callout).foregroundStyle(.orange).padding(10).frame(maxWidth: .infinity, alignment: .leading).themedSurface()
                        }
                    }
                }
            }
            Text("Wszystkie reguły wchodzą wyłączone, a nowe foldery w trybie podglądu: nic nie zmieni plików, dopóki tego nie włączysz.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
    }

    private func readyRow(_ item: HazelLibraryFolder) -> some View {
        let included = !importModel.skipped.contains(item.fileName)
        return HStack(alignment: .top, spacing: 10) {
            Toggle("", isOn: Binding(get: { included }, set: { importModel.setIncluded($0, fileName: item.fileName) })).labelsHidden().toggleStyle(.checkbox)
                .infoTip(L("Zaznaczony folder zostanie zaimportowany z regułami. Odznacz, żeby go pominąć; folder zmienisz przyciskiem „Zmień…”."))
            VStack(alignment: .leading, spacing: 3) {
                Text((item.folderPath ?? "") as String).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                Text(summary(item)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Zmień…") { pick(for: item) }.controlSize(.small)
        }
        .padding(10)
        .themedSurface()
        .opacity(included ? 1 : 0.55)
    }

    private func unresolvedRow(_ item: HazelLibraryFolder) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.fileName).font(.callout)
                Text(summary(item)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            Button("Wybierz folder…") { pick(for: item) }.controlSize(.small)
        }
        .padding(10)
        .themedSurface()
    }

    private func summary(_ item: HazelLibraryFolder) -> String {
        let names = item.rules.prefix(3).map(\.name).joined(separator: ", ")
        let more = item.rules.count > 3 ? L(" i \(item.rules.count - 3) więcej") : ""
        let attention = item.needsAttention > 0 ? L(" · \(item.needsAttention) do poprawki") : ""
        let hint = item.hint.map { L(" (w Hazelu: „\($0)”)") } ?? ""
        return L("\(item.rules.count) reguł\(hint), włączonych \(item.enabledCount)\(attention)") + (names.isEmpty ? "" : ": \(names)\(more)")
            + (item.notes.isEmpty ? "" : "\n" + item.notes.joined(separator: "\n"))
    }

    private func pick(for item: HazelLibraryFolder) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("Wybierz")
        panel.message = L("Folder, w którym mają działać reguły z pliku \(item.fileName).")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importModel.assignFolder(url.path, to: item.fileName)
    }
}
