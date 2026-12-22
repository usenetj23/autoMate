import AutoMateCore
import AutoMateApp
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
            if LoginItem.isEphemeral(Bundle.main.bundlePath) {
                Label(L("autoMate działa z folderu tymczasowego (otwarty prosto z pobranego pliku lub obrazu dysku). Zakończ go, przenieś autoMate.app do folderu Aplikacje i otwórz stamtąd: dopiero wtedy zgody i start przy logowaniu zostaną na stałe."), systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
            }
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
                        .infoTip(row.permission.grantTip)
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

private extension AppPermission {
    /// Tooltip text: why the permission matters and where to grant it in System Settings.
    var grantTip: String {
        switch self {
        case .calendars: L("Bez tej zgody autoMate nie widzi kalendarzy ani wydarzeń. Kliknij „Zezwól…” albo włącz autoMate w Ustawieniach systemowych → Prywatność i ochrona → Kalendarze (pełny dostęp).")
        case .reminders: L("Bez tej zgody autoMate nie widzi list ani przypomnień. Kliknij „Zezwól…” albo włącz autoMate w Ustawieniach systemowych → Prywatność i ochrona → Przypomnienia.")
        case .location: L("Potrzebna do odczytu nazwy sieci Wi-Fi, godzin wschodu i zachodu słońca oraz wyzwalacza „Miejsce”. Kliknij „Zezwól…” albo włącz autoMate w Ustawieniach systemowych → Prywatność i ochrona → Usługi lokalizacji.")
        case .bluetooth: L("Bez niej autoMate nie widzi urządzeń Bluetooth. Kliknij „Zezwól…” albo włącz autoMate w Ustawieniach systemowych → Prywatność i ochrona → Bluetooth.")
        case .accessibility: L("Pozwala odczytać tytuł okna na wierzchu. „Zezwól…” otwiera Ustawienia systemowe → Prywatność i ochrona → Dostępność: włącz tam autoMate, a jeśli go nie ma, dodaj go przyciskiem +. Gdy przełącznik jest włączony, a status to „Odmówiona”, wpis należy do innej kopii aplikacji: usuń go przyciskiem − i dodaj autoMate.app z folderu Aplikacje.")
        case .focus: L("Pozwala sprawdzić, czy tryb skupienia jest włączony. Kliknij „Zezwól…” albo włącz autoMate w Ustawieniach systemowych → Prywatność i ochrona → Skupienie.")
        case .notifications: L("Bez niej akcja „Powiadomienie” nie pokaże banera. Kliknij „Zezwól…” albo w Ustawieniach systemowych → Powiadomienia wybierz autoMate i włącz „Zezwalaj na powiadomienia”.")
        case .fullDiskAccess: L("Pozwala czytać Wiadomości i pliki w chronionych folderach. macOS nie pyta o tę zgodę sam: w Ustawieniach systemowych → Prywatność i ochrona → Pełny dostęp do dysku włącz autoMate (albo dodaj go przyciskiem +), potem uruchom program ponownie.")
        case .automation: L("Pozwala skryptom autoMate sterować innymi aplikacjami. Kliknij „Zezwól…”, a potem w Ustawieniach systemowych → Prywatność i ochrona → Automatyzacja rozwiń autoMate i włącz właściwą aplikację.")
        case .automationFinder: L("Pozwala autoMate sterować aplikacją Finder. Kliknij „Zezwól…”, żeby zgodzić się od razu, albo w Ustawieniach systemowych → Prywatność i ochrona → Automatyzacja rozwiń autoMate i włącz pozycję Finder.")
        case .automationTV: L("Pozwala autoMate sterować aplikacją TV. Kliknij „Zezwól…”, żeby zgodzić się od razu, albo w Ustawieniach systemowych → Prywatność i ochrona → Automatyzacja rozwiń autoMate i włącz pozycję TV.")
        case .automationMusic: L("Pozwala autoMate sterować aplikacją Muzyka. Kliknij „Zezwól…”, żeby zgodzić się od razu, albo w Ustawieniach systemowych → Prywatność i ochrona → Automatyzacja rozwiń autoMate i włącz pozycję Muzyka.")
        }
    }
}
