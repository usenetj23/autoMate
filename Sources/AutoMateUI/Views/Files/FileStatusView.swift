import AutoMateCore
import AutoMateFiles
import SwiftUI

/// Arkusz „Stan reguł”: foldery, ich stan i ostatnie akcje.
struct FileStatusView: View {
    let status: FileStatusModel
    let files: FileRulesModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Stan reguł plikowych").font(.title3.bold())
                if status.paused { Pill(text: L("wstrzymane"), tint: .orange) }
                Spacer()
                Button("Odśwież") { Task { await status.refresh(set: files.set) } }.controlSize(.small)
            }
            if let error = status.error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout) }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(status.folders) { line in
                        VStack(alignment: .leading, spacing: 3) {
                            Text((line.path as NSString).abbreviatingWithTildeInPath).font(.system(.callout, design: .monospaced)).lineLimit(1).truncationMode(.middle)
                            Text("\(line.state) · \(line.ruleSummary)").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading).themedSurface()
                    }
                    if status.folders.isEmpty { Text("Nie ma jeszcze żadnego folderu.").foregroundStyle(.secondary) }
                    Text("Ostatnie akcje").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 6)
                    ForEach(status.recent, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                    if status.recent.isEmpty { Text("Reguły jeszcze niczego nie zrobiły.").font(.caption).foregroundStyle(.secondary) }
                }
            }
            HStack { Spacer(); Button("Zamknij", action: close).buttonStyle(.themedPrimary) }
        }
        .padding(20)
        .frame(width: 560, height: 480)
        .themedSheet()
        .task { await status.refresh(set: files.set) }
    }
}
