import AutoMateCore
import SwiftUI

/// Zawartość menu w pasku: motywowany panel zamiast `NSMenu` (jak w Intermezzo). Obserwuje model, więc liczba wyzwalaczy
/// i błędy odświeżają się na żywo, dopóki panel jest otwarty.
struct StatusMenuView: View {
    static let width: CGFloat = 288

    let model: MainWindowModel
    let actions: StatusBarController.Actions
    let dismiss: () -> Void
    @Environment(\.surfaceTheme) private var theme

    private var content: StatusMenuContent {
        .make(activeCount: model.activeTriggerCount, errors: model.status.errorMessages, paused: model.status.paused)
    }

    var body: some View {
        let content = content
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: model.status.symbolName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(model.status.errorMessages.isEmpty ? theme.accent : .orange)
                Text("autoMate").font(.system(size: 15, weight: .semibold))
                Spacer()
            }
            .padding(.horizontal, 6)
            Text(content.activeLine)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
            ForEach(content.errorLines, id: \.self) { line in
                Text(line)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
            if let files = model.fileRules, !files.set.folders.isEmpty {
                Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 6)
                Text("Foldery z regułami").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6)
                ForEach(files.set.folders) { folder in
                    Toggle(isOn: Binding(get: { folder.enabled }, set: { value in Task { await files.setFolderEnabled(folder.id, value) } })) {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(files.displayName(of: folder)).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                                .help((folder.path as NSString).abbreviatingWithTildeInPath)
                            let detail = [folder.group, folder.previewOnly ? L("tryb podglądu") : nil].compactMap { $0 }.joined(separator: " · ")
                            if !detail.isEmpty { Text(detail).font(.caption2).foregroundStyle(.secondary) }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .infoTip(L("Włącza albo wyłącza reguły plikowe tego folderu. Wyłączony folder nie jest obsługiwany, dopóki go nie włączysz; reguły zostają zapisane."))
                    .padding(.horizontal, 6)
                }
            }
            Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 6)
            if let version = UpdatesModel.shared.pendingVersion {
                MenuRow(title: L("Aktualizacja \(version)…"), symbol: "arrow.down.circle", subtitle: L("nowa wersja autoMate")) {
                    run { UpdatesModel.shared.checkNow() }
                }
            }
            MenuRow(title: L("Otwórz autoMate…"), symbol: "macwindow") { run(actions.open) }
            MenuRow(title: content.pauseTitle, symbol: model.status.paused ? "play.circle" : "pause.circle") { run(actions.togglePause) }
            MenuRow(title: L("O autoMate"), symbol: "info.circle") { run(actions.about) }
            MenuRow(title: L("Zakończ autoMate"), symbol: "power", subtitle: L("wyłącza wyzwalacze"), destructive: true) { run(actions.quit) }
        }
        .padding(12)
        .frame(width: Self.width)
        .foregroundStyle(.white)
    }

    private func run(_ action: () -> Void) {
        dismiss()
        action()
    }
}

private struct MenuRow: View {
    let title: String
    let symbol: String
    var subtitle: String?
    var destructive = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.surfaceTheme) private var theme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .frame(width: 20)
                    .foregroundStyle(destructive ? Color.red.opacity(0.9) : theme.accent)
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    if let subtitle { Text(subtitle).font(.caption2).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
            .background(Color.white.opacity(hovering ? 0.12 : 0.0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(title)
    }
}
