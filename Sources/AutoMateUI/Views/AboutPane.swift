import AppKit
import AutoMateCore
import SwiftUI

/// „O autoMate”: wersja, czym jest program, strona dobrowolnych wpłat i użyte biblioteki. Żadna funkcja nie zależy od wpłaty.
struct AboutPane: View {
    static let donationPage = URL(string: "https://github.com/sponsors/usenetj23")!
    private static let yamsPage = URL(string: "https://github.com/jpsim/Yams")!
    private static let sparklePage = URL(string: "https://sparkle-project.org")!
    @Environment(\.openURL) private var openURL

    private var version: String? { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String }

    var body: some View {
        Section {
            HStack(spacing: 16) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("autoMate").font(.title.weight(.semibold))
                    if let version { Text("Wersja \(version)").foregroundStyle(.secondary).textSelection(.enabled) }
                    Text("Wyzwalacze i reguły plikowe dla Maca.")
                }
            }
            .padding(.vertical, 6)
        }
        UpdatesSection(model: UpdatesModel.shared)
        Section {
            LabeledContent("Dobrowolna wpłata") {
                Button { openURL(Self.donationPage) } label: { Label("Postaw kawę…", systemImage: "heart") }
            }
        } header: {
            Text("Wsparcie")
        } footer: {
            Text("autoMate jest darmowe, ze wszystkimi funkcjami. Żadna nie zależy od wpłaty.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        Section("Prywatność") {
            Text("Wyzwalacze, reguły i historia są tylko na tym Macu. autoMate nie ma konta, statystyk ani własnego serwera. Sprawdzanie aktualizacji pobiera z GitHuba tylko listę wydań.")
        }
        Section("Użyte biblioteki") {
            LabeledContent("Yams (MIT)") {
                Button { openURL(Self.yamsPage) } label: { Label("Otwórz stronę", systemImage: "arrow.up.right.square") }
            }
            LabeledContent("Sparkle (MIT)") {
                Button { openURL(Self.sparklePage) } label: { Label("Otwórz stronę", systemImage: "arrow.up.right.square") }
            }
        }
    }
}

/// Tryb aktualizacji i „Sprawdź teraz”. Sprawdzanie, pobieranie i instalację prowadzi Sparkle (cel `automate`).
private struct UpdatesSection: View {
    let model: UpdatesModel

    var body: some View {
        Section {
            if model.isAvailable {
                Picker("Nowe wersje", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                    Text("Sprawdzaj tylko na żądanie").tag(UpdateMode.off)
                    Text("Sprawdzaj codziennie i pytaj").tag(UpdateMode.notify)
                    Text("Instaluj automatycznie").tag(UpdateMode.install)
                }
                .infoTip(L("Jak autoMate szuka nowych wersji. Tylko na żądanie: wyłącznie po „Sprawdź teraz…”. Codziennie i pytaj: sprawdza raz dziennie i pyta przed instalacją. Instaluj automatycznie: sam pobiera nową wersję."))
                LabeledContent("Aktualizacje") {
                    Button { model.checkNow() } label: { Label("Sprawdź teraz…", systemImage: "arrow.down.circle") }
                        .disabled(!model.canCheck)
                }
            } else {
                Text("Ta kompilacja nie ma klucza aktualizacji (wersja deweloperska), więc nie sprawdza nowych wydań.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Aktualizacje")
        } footer: {
            Text("Każda aktualizacja jest podpisana i sprawdzana przed instalacją. „Instaluj automatycznie” instaluje nową wersję przy zamknięciu autoMate.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
