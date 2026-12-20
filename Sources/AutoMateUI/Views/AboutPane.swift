import AppKit
import AutoMateCore
import SwiftUI

/// „O autoMate”: wersja, czym jest program, strona dobrowolnych wpłat i użyte biblioteki. Żadna funkcja nie zależy od wpłaty.
struct AboutPane: View {
    static let donationPage = URL(string: "https://github.com/sponsors/usenetj23")!
    private static let yamsPage = URL(string: "https://github.com/jpsim/Yams")!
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
            Text("Wyzwalacze, reguły i historia są tylko na tym Macu. autoMate nie ma konta, statystyk ani własnego serwera.")
        }
        Section("Użyte biblioteki") {
            LabeledContent("Yams (MIT)") {
                Button { openURL(Self.yamsPage) } label: { Label("Otwórz stronę", systemImage: "arrow.up.right.square") }
            }
        }
    }
}
