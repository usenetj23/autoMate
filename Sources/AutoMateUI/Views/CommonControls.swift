import AppKit
import AutoMateCore
import AutoMateTriggers
import SwiftUI

/// Pole szukania używane na liście wyzwalaczy, aplikacji i skrótów.
struct SearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Wyczyść")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .themedSurface(cornerRadius: 7)
    }
}

/// Mała etykieta przy pozycji listy (typ VPN, stan, „wkrótce”).
struct Pill: View {
    let text: String
    var tint: Color = .secondary

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.15), in: .capsule)
    }
}

/// Wybór zdarzeń: przełącznik segmentowy, a gdy nazwy nie zmieściłyby się w wierszu, pola wyboru w kolumnach.
struct EventPicker: View {
    let options: [TriggerEvent]
    @Binding var selection: Set<TriggerEvent>

    /// Przełącznik segmentowy się nie zawija: dłuższy rozpychał formularz poza okno.
    private static let maxSegmentedCharacters = 60
    private static let columnWidth: CGFloat = 190

    private var fitsInRow: Bool { options.map(\.label.count).reduce(0, +) <= Self.maxSegmentedCharacters }

    var body: some View {
        if fitsInRow {
            HStack {
                MultiSegmentedControl(options: options, selection: $selection)
                Spacer(minLength: 0)
            }
        } else {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.columnWidth), alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(options, id: \.self) { event in
                    Toggle(event.label, isOn: Binding(
                        get: { selection.contains(event) },
                        set: { selection = $0 ? selection.union([event]) : selection.subtracting([event]) }))
                        .toggleStyle(.checkbox)
                }
            }
        }
    }
}

/// Wielokrotny wybór w postaci natywnego przełącznika segmentowego (SwiftUI ma tylko jednokrotny).
struct MultiSegmentedControl: NSViewRepresentable {
    let options: [TriggerEvent]
    @Binding var selection: Set<TriggerEvent>

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(
            labels: options.map(\.label), trackingMode: .selectAny,
            target: context.coordinator, action: #selector(Coordinator.changed(_:)))
        control.setContentHuggingPriority(.required, for: .horizontal)
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        context.coordinator.apply = { control in
            selection = Set(options.indices.filter(control.isSelected(forSegment:)).map { options[$0] })
        }
        for (index, option) in options.enumerated() {
            control.setSelected(selection.contains(option), forSegment: index)
        }
    }

    @MainActor final class Coordinator: NSObject {
        var apply: ((NSSegmentedControl) -> Void)?
        @objc func changed(_ sender: NSSegmentedControl) { apply?(sender) }
    }
}

/// Komunikat o braku zgody z przyciskiem do właściwego panelu Ustawień.
struct PermissionNotice: View {
    let permission: Permission
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(permission.deniedMessage, systemImage: "lock.trianglebadge.exclamationmark")
                .foregroundStyle(.orange)
            if let url = permission.settingsURL {
                Button("Otwórz Ustawienia prywatności") { openURL(url) }
            }
        }
    }
}

/// Wiersz z polem wyboru na liście elementów z systemu.
struct ChoiceToggle<Trailing: View>: View {
    let isOn: Bool
    let toggle: () -> Void
    let title: String
    var isMissing = false
    @ViewBuilder var trailing: Trailing

    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { _ in toggle() })) {
            HStack(spacing: 8) {
                Text(title).lineLimit(1)
                trailing
                if isMissing { Pill(text: L("brak w systemie"), tint: .orange) }
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.checkbox)
    }
}

extension Color {
    /// `#RRGGBB`; `nil` przy innym formacie.
    init?(hex: String?) {
        guard var text = hex else { return nil }
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        self.init(
            red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }
}
