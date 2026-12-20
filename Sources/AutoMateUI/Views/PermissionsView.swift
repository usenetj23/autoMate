import AutoMateCore
import AppKit
import SwiftUI

/// Zakładka „Uprawnienia”: lista zgód ze statusem i przyciskami, reset, odświeżanie i ponowne uruchomienie.
struct PermissionsView: View {
    let model: PermissionsModel
    @Environment(\.openURL) private var openURL
    @State private var isConfirmingResetAll = false
    @State private var pendingReset: AppPermission?

    var body: some View {
        Section("Uprawnienia systemowe") {
            ForEach(model.rows) { row in
                PermissionRowView(
                    row: row,
                    request: { Task { await model.request(row.permission) } },
                    openSettings: { openURL(row.permission.settingsURL) },
                    reset: { pendingReset = row.permission },
                    canReset: model.canReset && row.canReset,
                    isBusy: model.isBusy)
            }
            HStack {
                Button("Odśwież") { Task { await model.refresh() } }
                if model.canSendTest {
                    Button("Wyślij testowe") { Task { await model.sendTestNotification() } }
                }
                Button("Resetuj wszystkie…", role: .destructive) { isConfirmingResetAll = true }
                    .disabled(!model.canReset || model.isBusy)
                Spacer()
                if model.canRestart { Button("Uruchom ponownie") { model.restart() } }
            }
            if let message = model.message {
                Text(message).font(.callout)
            }
            Text(footer).font(.caption).foregroundStyle(.secondary)
        }
        .task { await model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await model.refresh() }
        }
        .confirmationDialog(
            "Zresetować wszystkie zgody autoMate?", isPresented: $isConfirmingResetAll, titleVisibility: .visible
        ) {
            Button("Resetuj wszystkie", role: .destructive) { Task { await model.resetAll() } }
        } message: {
            Text("System zapyta ponownie przy następnym użyciu. Lokalizacji i powiadomień nie da się zresetować stąd: zmienisz je w Ustawieniach systemowych.")
        }
        .confirmationDialog(
            "Zresetować zgodę: \(pendingReset?.title ?? "")?",
            isPresented: Binding(get: { pendingReset != nil }, set: { if !$0 { pendingReset = nil } }),
            titleVisibility: .visible
        ) {
            if let permission = pendingReset {
                Button("Resetuj", role: .destructive) { Task { await model.reset(permission) } }
            }
        } message: {
            Text("System zapyta ponownie przy następnym użyciu.")
        }
    }

    private var footer: String {
        var text = L("Po zmianie zgody w Ustawieniach systemowych kliknij „Uruchom ponownie”: macOS często pokazuje nowy stan dopiero świeżo uruchomionej aplikacji. ")
            + L("Jeśli przełącznik w Ustawieniach jest włączony, a autoMate nadal widzi odmowę, aplikację przebudowano z innym podpisem: użyj „Resetuj wszystkie…” i zezwól ponownie.")
        if !model.canReset { text += L(" Reset działa tylko w aplikacji uruchomionej jako pakiet .app.") }
        return text
    }
}

private struct PermissionRowView: View {
    let row: PermissionRow
    let request: () -> Void
    let openSettings: () -> Void
    let reset: () -> Void
    let canReset: Bool
    let isBusy: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            statusIcon.frame(width: 22).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(row.permission.title).font(.headline)
                    Text(row.status.label).font(.caption).foregroundStyle(.secondary)
                }
                Text(row.permission.purpose).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                if row.canRequest { Button("Zezwól…", action: request).disabled(isBusy) }
                if row.needsSettings || row.status == .unknown { Button("Otwórz Ustawienia…", action: openSettings) }
                if canReset { Button("Resetuj", action: reset).disabled(isBusy) }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var statusIcon: some View {
        switch row.status {
        case .granted: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .denied, .restricted: Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .notDetermined: Image(systemName: "questionmark.circle").foregroundStyle(.orange)
        case .unknown: Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}
