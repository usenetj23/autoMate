import SwiftUI

/// Wspólny układ okna głównego: jedna kolumna boczna o tej samej szerokości dla wszystkich sekcji, żeby przełączanie
/// „Wyzwalacze | Pliki” nie zmieniało szerokości prawej części.
enum WindowLayout {
    static let sidebarMin: CGFloat = 260
    static let sidebarIdeal: CGFloat = 300
    static let sidebarMax: CGFloat = 420
    static let minWidth: CGFloat = 860
    static let minHeight: CGFloat = 560
}

/// Styl przycisków w kolorach motywu. Ustawiony raz w `ThemedWindow`, więc obejmuje całą aplikację; wyjątki (`.plain`, `.borderless`,
/// `.themedPrimary`, `.themedDestructive`) wybiera się na konkretnym przycisku.
struct ThemedButtonStyle: ButtonStyle {
    enum Kind { case secondary, primary, destructive }
    var kind: Kind = .secondary

    @Environment(\.surfaceTheme) private var theme
    @Environment(\.controlSize) private var size
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let small = size == .small || size == .mini
        let kind = configuration.role == .destructive ? Kind.destructive : self.kind
        let tint: Color = kind == .destructive ? .red : theme.accent
        let pressed = configuration.isPressed
        return configuration.label
            .lineLimit(1)                                   // etykieta przycisku nie zawija się w dwa wiersze
            .fixedSize(horizontal: true, vertical: false)   // przycisk ma szerokość tekstu, nie kurczy się w ciasnym wierszu
            .font(small ? .callout : .body)
            .fontWeight(kind == .primary ? .semibold : .regular)
            .foregroundStyle(kind == .primary ? Color.white : (kind == .destructive ? Color.red : Color.primary))
            .padding(.horizontal, small ? 9 : 12)
            .padding(.vertical, small ? 3 : 5)
            .background {
                RoundedRectangle(cornerRadius: small ? 6 : 8, style: .continuous)
                    .fill(kind == .primary ? tint.opacity(pressed ? 0.75 : 0.95) : Color.white.opacity(pressed ? 0.20 : 0.10))
            }
            .overlay {
                RoundedRectangle(cornerRadius: small ? 6 : 8, style: .continuous)
                    .strokeBorder(kind == .primary ? Color.white.opacity(0.18) : (kind == .destructive ? Color.red.opacity(0.4) : Color.white.opacity(0.16)), lineWidth: 0.75)
            }
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

extension ButtonStyle where Self == ThemedButtonStyle {
    static var themedSecondary: ThemedButtonStyle { ThemedButtonStyle(kind: .secondary) }
    static var themedPrimary: ThemedButtonStyle { ThemedButtonStyle(kind: .primary) }
    static var themedDestructive: ThemedButtonStyle { ThemedButtonStyle(kind: .destructive) }
}

/// Powierzchnia karty w motywie (zamiast systemowych materiałów, które nie znają skórek).
struct ThemedSurface: ViewModifier {
    var cornerRadius: CGFloat = 10
    var highlighted = false
    @Environment(\.surfaceTheme) private var theme

    func body(content: Content) -> some View {
        content
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(highlighted ? theme.accent : Color.white.opacity(0.12), lineWidth: highlighted ? 1.2 : 0.75)
            }
    }
}

extension View {
    func themedSurface(cornerRadius: CGFloat = 10, highlighted: Bool = false) -> some View {
        modifier(ThemedSurface(cornerRadius: cornerRadius, highlighted: highlighted))
    }
}

/// Dolny pasek kolumny bocznej: ten sam układ, odstępy i styl w każdej sekcji. Główne działania po lewej, drugorzędne ikony po prawej.
struct SidebarFooter<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            Divider().overlay(Color.white.opacity(0.08))
            HStack(spacing: 8) {
                leading
                Spacer(minLength: 0)
                trailing
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
        }
    }
}

/// Przycisk-ikona na pasku bocznym (ustawienia, historia, import).
struct SidebarIconButton: View {
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: systemImage).frame(width: 18, height: 18) }
            .buttonStyle(.themedSecondary)
            .help(help)
            .accessibilityLabel(help)
    }
}

/// Wygląd arkusza (sheet): arkusz jest osobnym oknem, więc dostaje motyw, przycisk i tło tak samo jak okno główne.
struct ThemedSheet: ViewModifier {
    @AppStorage(SurfaceTheme.key) private var themeRaw = SurfaceTheme.navy.rawValue
    @AppStorage(SurfaceTheme.tintKey) private var tintHex = ""

    func body(content: Content) -> some View {
        let theme = SurfaceTheme(stored: themeRaw)
        content
            .environment(\.surfaceTheme, theme)
            .buttonStyle(.themedSecondary)
            .scrollContentBackground(.hidden)
            .background(ThemeBackdrop(theme: theme, tintHex: tintHex.isEmpty ? nil : tintHex))
            .background(WindowTranslucency(translucent: theme == .glass))
            .preferredColorScheme(.dark)
            .tint(theme.accent)
    }
}

extension View {
    func themedSheet() -> some View { modifier(ThemedSheet()) }
}
