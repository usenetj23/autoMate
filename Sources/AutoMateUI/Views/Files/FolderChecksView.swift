import AutoMateCore
import AutoMateFiles
import SwiftUI

/// Lista sprawdzeń reguł folderu (wiersz: czas, plik, reguła, wynik).
struct FolderChecksView: View {
    let model: FolderChecksModel
    /// Wiersze do pokazania: lista w folderze dostaje `model.recent`, okno pełnej historii `model.checks`.
    let rows: [RuleCheck]

    static func label(_ outcome: RuleCheckOutcome) -> String {
        switch outcome {
        case .matched: L("pasuje")
        case .notMatched: L("nie pasuje")
        case .unknown: L("nieznane")
        case .alreadyApplied: L("już zadziałała")
        }
    }

    private func tint(_ outcome: RuleCheckOutcome) -> Color {
        switch outcome {
        case .matched: .green
        case .notMatched: .secondary
        case .unknown: .orange
        case .alreadyApplied: .blue
        }
    }

    var body: some View {
        if let error = model.error { Text(error).font(.callout).foregroundStyle(.orange) }
        if rows.isEmpty {
            Text("Brak sprawdzeń: reguły jeszcze nie oceniały plików w tym folderze.").font(.callout).foregroundStyle(.secondary)
        }
        ForEach(rows) { check in
            HStack(spacing: 8) {
                Text(check.timestamp, format: .dateTime.day().month().hour().minute())
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().frame(width: 88, alignment: .leading)
                VStack(alignment: .leading, spacing: 1) {
                    Text((check.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                    Text(check.ruleName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                Pill(text: Self.label(check.outcome), tint: tint(check.outcome))
            }
            .help([check.path, check.note].compactMap { $0 }.joined(separator: "\n"))
        }
    }
}

/// Okno z całą historią wywołań folderu (strony po `pageSize`, starsze na żądanie).
struct FullChecksLogView: View {
    let model: FolderChecksModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Pełna historia wywołań").font(.headline)
                Spacer()
                Text("Wczytano: \(model.checks.count)").font(.caption).foregroundStyle(.secondary)
                Button("Zamknij") { Task { await model.closeFull() } }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            Form {
                Section { Text(model.summary).font(.caption).foregroundStyle(.secondary) }
                Section {
                    FolderChecksView(model: model, rows: model.checks)
                    if model.hasMoreOlder {
                        Button("Wczytaj starsze (\(FolderChecksModel.pageSize))") { Task { await model.loadOlder() } }
                    }
                }
            }
            .formStyle(.grouped)
        }
        .frame(minWidth: 680, idealWidth: 780, minHeight: 480, idealHeight: 640)
        .themedSheet()
    }
}
