import AutoMateCore
import SwiftUI

/// Wybór motywu wyglądu (jak w Intermezzo): siatka kart z podglądem i, dla „Kolorowane” i „Szkło”, własne zabarwienie.
struct AppearanceSection: View {
    @AppStorage(SurfaceTheme.key) private var themeRaw = SurfaceTheme.navy.rawValue
    @AppStorage(SurfaceTheme.tintKey) private var tintHex = ""

    private var theme: SurfaceTheme { SurfaceTheme(stored: themeRaw) }

    private var tintBinding: Binding<Color> {
        Binding(
            get: {
                let c = SurfaceTint.resolved(hex: tintHex.isEmpty ? nil : tintHex)
                return Color(red: c.red, green: c.green, blue: c.blue)
            },
            set: { color in
                guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
                tintHex = SurfaceTint.hex(red: ns.redComponent, green: ns.greenComponent, blue: ns.blueComponent)
            })
    }

    var body: some View {
        Section {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(SurfaceTheme.allCases) { candidate in
                    ThemeCard(theme: candidate, tintHex: tintHex.isEmpty ? nil : tintHex, selected: candidate == theme) {
                        themeRaw = candidate.rawValue
                    }
                }
            }
            .padding(.vertical, 4)
            if theme == .navy || theme == .glass {
                HStack {
                    ColorPicker(theme == .navy ? "Kolor" : "Zabarwienie szkła", selection: tintBinding, supportsOpacity: false)
                        .infoTip(L("Kliknij próbkę i wybierz kolor w oknie kolorów macOS. „Przywróć domyślny” wraca do koloru motywu."))
                    if !tintHex.isEmpty { Button("Przywróć domyślny") { tintHex = "" }.controlSize(.small) }
                }
                Text(theme == .navy
                     ? "Odcień całego okna, pływającej ikony i menu paska. Dół jest zawsze ciemniejszy."
                     : "Szkło jest przezroczyste i rozmywa to, co leży za oknem. Bez wybranego koloru nie jest zabarwione.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("Wygląd")
                .infoTip(L("Kliknij kartę, żeby wybrać motyw tła okna, pływającej ikony i menu w pasku. Zmiana działa od razu."))
        } footer: {
            Text("Wspólny motyw okna, pływającej ikony i menu w pasku.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct ThemeCard: View {
    let theme: SurfaceTheme
    let tintHex: String?
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    LinearGradient(
                        colors: [Color(red: 0.16, green: 0.22, blue: 0.34), Color(red: 0.08, green: 0.09, blue: 0.12)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)
                    SurfaceBackground(theme: theme, corner: 12, tintHex: tintHex).padding(10)
                    HStack(spacing: 8) {
                        Circle().fill(theme.accent).frame(width: 12, height: 12)
                        Image(systemName: "bolt.horizontal.circle").font(.system(size: 15, weight: .semibold))
                    }
                }
                .frame(height: 74)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .environment(\.colorScheme, .dark)
                VStack(alignment: .leading, spacing: 1) {
                    Text(theme.title).font(.system(size: 13, weight: .semibold))
                    Text(theme.subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .background(Color.white.opacity(selected ? 0.07 : 0.03), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? theme.accent : Color.white.opacity(0.10), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(theme.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
