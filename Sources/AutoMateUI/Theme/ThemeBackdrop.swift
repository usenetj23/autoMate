import SwiftUI

/// Tło okna głównego w kolorach motywu (kolumny listy i formularza). Szkło jest przezroczyste i rozmywa to, co leży za
/// oknem (okno robi się przezroczyste przez `WindowTranslucency`); pozostałe motywy są nieprzezroczyste.
struct ThemeBackdrop: View {
    let theme: SurfaceTheme
    var tintHex: String?

    var body: some View {
        ZStack {
            if theme != .glass { Color(red: 0.07, green: 0.08, blue: 0.10) }
            switch theme {
            case .navy:
                let tint = SurfaceTheme.tintGradient(hex: tintHex)
                LinearGradient(colors: [tint.top, tint.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
            case .glass:
                // Rozmycie tego, co za oknem, daje `WindowTranslucency` (efekt pod widokiem treści); tu tylko przyciemnienie.
                Color.black.opacity(0.30)
                if let hex = tintHex, let c = SurfaceTint.rgb(fromHex: hex) {
                    Color(red: c.red, green: c.green, blue: c.blue).opacity(0.18)
                }
            case .frost:
                LinearGradient(colors: [Color(white: 0.30), Color(white: 0.17)], startPoint: .top, endPoint: .bottom)
                tile(SurfaceTexture.grain)
            case .animated, .aluminium, .inox, .holo:
                SurfaceBackground(theme: theme, corner: 0)
            }
        }
        .ignoresSafeArea()
    }

    @ViewBuilder private func tile(_ image: CGImage?) -> some View {
        if let image { Image(decorative: image, scale: 1).resizable(resizingMode: .tile) }
    }
}

/// Tło jednej kolumny okna (lista i formularz mają własne, jak w Intermezzo).
struct ThemedColumn: ViewModifier {
    @AppStorage(SurfaceTheme.key) private var themeRaw = SurfaceTheme.navy.rawValue
    @AppStorage(SurfaceTheme.tintKey) private var tintHex = ""

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(ThemeBackdrop(theme: SurfaceTheme(stored: themeRaw), tintHex: tintHex.isEmpty ? nil : tintHex))
            .overlay(alignment: .top) { ToolbarScrim() }
    }
}

/// Pas pod paskiem tytułu i narzędzi: treść okna sięga pod pasek (pełnoekranowa zawartość), więc bez niego przewijany tekst przeświecałby przez
/// przyciski i pasek byłby nieczytelny. Rozmyty i przyciemniony pas ma wysokość paska (obszar bezpieczny u góry), a przyciski leżą nad nim.
private struct ToolbarScrim: View {
    var body: some View {
        GeometryReader { proxy in
            let height = proxy.safeAreaInsets.top
            if height > 0 {
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay(Color.black.opacity(0.28))
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 0.5) }
                    .frame(height: height)
                    .offset(y: -height)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// Reszta wyglądu okna: akcent, ciemny schemat, przezroczystość okna dla „Szkła” i motyw w środowisku.
struct ThemedWindow: ViewModifier {
    @AppStorage(SurfaceTheme.key) private var themeRaw = SurfaceTheme.navy.rawValue

    func body(content: Content) -> some View {
        let theme = SurfaceTheme(stored: themeRaw)
        content
            .environment(\.surfaceTheme, theme)
            .buttonStyle(.themedSecondary)
            .background(WindowTranslucency(translucent: theme == .glass))
            .toolbarBackground(.hidden, for: .windowToolbar)
            .preferredColorScheme(.dark)
            .tint(theme.accent)
    }
}

extension View {
    func themedWindow() -> some View { modifier(ThemedWindow()) }
    func themedColumn() -> some View { modifier(ThemedColumn()) }
}
