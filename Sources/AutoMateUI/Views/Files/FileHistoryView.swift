import AutoMateCore
import AutoMateFiles
import SwiftUI

struct FileHistoryView: View {
    let model: FileHistoryModel

    var body: some View {
        Form {
            Section {
                Picker("Pokaż", selection: Binding(get: { model.statusFilter }, set: { model.statusFilter = $0; Task { await model.refresh() } })) {
                    Text("Wszystko").tag(HistoryStatus?.none)
                    Text("Wykonane").tag(HistoryStatus?.some(.applied))
                    Text("Podglądy").tag(HistoryStatus?.some(.previewed))
                    Text("Pominięte").tag(HistoryStatus?.some(.skipped))
                    Text("Błędy").tag(HistoryStatus?.some(.failed))
                    Text("Cofnięte").tag(HistoryStatus?.some(.undone))
                }
                .infoTip(L("Zawęża historię do wpisów o wybranym stanie. „Podglądy” to akcje zaplanowane w trybie podglądu, które niczego nie zmieniły."))
                if let message = model.message { Text(message).font(.callout).foregroundStyle(.secondary) }
            }
            if model.batches.isEmpty { Section { Text("Historia jest pusta.").foregroundStyle(.secondary) } }
            HistoryBatchSections(model: model, batches: model.batches)
            if model.hasOlderEntries {
                Section {
                    Button("Pokaż pełny log…") { Task { await model.openFullLog() } }
                } footer: {
                    Text("Tu widać tylko \(FileHistoryModel.recentCount) najnowszych wpisów.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section {
                Button("Wyczyść historię…", role: .destructive) { model.requestClear() }
            } footer: {
                Text("Czyszczenie usuwa tylko wpisy dziennika, nie pliki. Cofnąć będzie się już nie dało.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await model.refresh() }
        .sheet(isPresented: Binding(get: { model.isShowingFullLog }, set: { if !$0 { Task { await model.closeFullLog() } } })) {
            FullHistoryLogView(model: model)
        }
        .alert("Wyczyścić historię?", isPresented: Binding(get: { model.isConfirmingClear }, set: { if !$0 { model.cancelClear() } })) {
            Button("Wyczyść", role: .destructive) { Task { await model.confirmClear() } }
            Button("Anuluj", role: .cancel) { model.cancelClear() }
        } message: { Text("Wpisy znikną, a akcji z nich nie da się już cofnąć.") }
    }
}

/// Lista partii z wpisami i cofaniem; wspólna dla listy głównej i okna pełnego logu.
struct HistoryBatchSections: View {
    let model: FileHistoryModel
    let batches: [FileHistoryModel.Batch]

    var body: some View {
            ForEach(batches) { batch in
                Section {
                    ForEach(batch.entries) { entry in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(entry.ruleName): \(entry.action)").font(.callout)
                                Text(entry.sourcePath + (entry.destinationPath.map { " → \($0)" } ?? "")).font(.caption).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                                if let message = entry.message { Text(message).font(.caption2).foregroundStyle(.secondary).lineLimit(2) }
                            }
                            Spacer()
                            Pill(text: Self.label(entry.status), tint: Self.tint(entry.status))
                            if model.canUndo(entry) { Button("Cofnij") { Task { await model.undo(entry) } }.controlSize(.small) }
                        }
                    }
                } header: {
                    HStack {
                        Text(batch.date.formatted(date: .abbreviated, time: .standard))
                        Spacer()
                        if batch.hasUndoable { Button("Cofnij całą partię") { Task { await model.undoBatch(batch.id) } }.controlSize(.small) }
                    }
                }
            }
    }

    static func label(_ status: HistoryStatus) -> String {
        switch status {
        case .applied: L("wykonano")
        case .skipped: L("pominięto")
        case .failed: L("błąd")
        case .previewed: L("podgląd")
        case .undone: L("cofnięto")
        }
    }

    static func tint(_ status: HistoryStatus) -> Color {
        switch status {
        case .applied: .green
        case .failed: .red
        case .skipped: .orange
        case .previewed: .blue
        case .undone: .secondary
        }
    }
}

/// Okno z całym dziennikiem (strony po `pageSize`, starsze wczytywane na żądanie).
struct FullHistoryLogView: View {
    let model: FileHistoryModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Pełny log historii").font(.headline)
                Spacer()
                Text("Wczytano wpisów: \(model.entries.count)").font(.caption).foregroundStyle(.secondary)
                Button("Zamknij") { Task { await model.closeFullLog() } }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            Form {
                if let message = model.message { Section { Text(message).font(.callout).foregroundStyle(.secondary) } }
                HistoryBatchSections(model: model, batches: model.allBatches)
                if model.hasMoreOlder {
                    Section { Button("Wczytaj starsze (\(FileHistoryModel.pageSize))") { Task { await model.loadOlder() } } }
                }
            }
            .formStyle(.grouped)
        }
        .frame(minWidth: 760, idealWidth: 860, minHeight: 520, idealHeight: 680)
        .themedSheet()
    }
}
