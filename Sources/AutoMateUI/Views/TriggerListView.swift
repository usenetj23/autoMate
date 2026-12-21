import AutoMateCore
import AutoMateTriggers
import SwiftUI

/// Lewa kolumna: wyszukiwarka, błędy plików, wyzwalacze w sekcjach, „Nowy wyzwalacz”.
struct TriggerListView: View {
    let model: MainWindowModel

    var body: some View {
        @Bindable var listModel = model.list
        VStack(spacing: 0) {
            SearchField(prompt: L("Szukaj wyzwalaczy"), text: $listModel.searchText)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            StatusBanners(model: model)
            list
            footer
        }
    }

    private var selection: Binding<WindowRoute?> {
        Binding(
            get: { model.route == .none ? nil : model.route },
            set: { model.navigate(to: $0 ?? .none) })
    }

    @ViewBuilder private var list: some View {
        let sections = model.list.sections
        if sections.isEmpty {
            Text(model.list.triggers.isEmpty ? "Lista jest pusta." : "Nic nie pasuje do wyszukiwania.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(selection: selection) {
                ForEach(sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.triggers) { trigger in
                            TriggerRow(model: model, trigger: trigger)
                                .tag(WindowRoute.trigger(trigger.id))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    private var footer: some View {
        SidebarFooter {
            Button { model.navigate(to: .add) } label: { Label("Nowy wyzwalacz", systemImage: "plus") }
        } trailing: {
            SidebarIconButton(systemImage: "gearshape", help: L("Ustawienia")) { model.navigate(to: .settings) }
        }
    }
}

/// Wiersz: kropka stanu, nazwa, „ostatnio: …”.
private struct TriggerRow: View {
    let model: MainWindowModel
    let trigger: Trigger

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StateDot(
                enabled: trigger.enabled, paused: model.status.paused,
                problem: model.list.sourceProblem(for: trigger))
            VStack(alignment: .leading, spacing: 2) {
                Text(trigger.name)
                    .lineLimit(1)
                    .foregroundStyle(trigger.enabled ? .primary : .secondary)
                if let run = model.list.lastRun(for: trigger.id) {
                    lastRunLine(run)
                }
                if let problem = model.list.sourceProblem(for: trigger) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
                if let problem = model.list.shortcutProblem(for: trigger) {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button(trigger.enabled ? "Wyłącz" : "Włącz") { model.toggleEnabled(trigger) }
        }
    }

    private func lastRunLine(_ run: TriggerRun) -> some View {
        let failure = run.outcome.failureMessage
        // Co minutę od nowa: „dziś 17:30” po północy ma przejść we „wczoraj” także przy otwartym oknie (tylko ten wiersz).
        return TimelineView(.everyMinute) { _ in Text(model.lastRunText(run)) }
            .font(.caption)
            .foregroundStyle(failure == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
            .lineLimit(1)
            .help(failure ?? run.detail ?? "")
    }
}

private struct StateDot: View {
    let enabled: Bool
    let paused: Bool
    /// Włączony, ale źródło nie działa (brak zgody): kropka nie może udawać, że wszystko gra.
    let problem: String?

    private var description: String {
        if !enabled { return L("Wyłączony") }
        return problem ?? (paused ? L("Wstrzymany") : L("Włączony"))
    }

    var body: some View {
        Group {
            if enabled {
                Circle().fill(problem != nil ? Color.red : paused ? Color.orange : Color.green)
            } else {
                Circle().strokeBorder(Color.secondary, lineWidth: 1.5)
            }
        }
        .frame(width: 8, height: 8)
        .help(description)
        .accessibilityLabel(description)
    }
}

/// Błędy plików i zapisu, widoczne nad listą.
private struct StatusBanners: View {
    let model: MainWindowModel

    var body: some View {
        let status = model.status
        let messages = status.errorMessages + [model.list.saveError, model.openTriggersError].compactMap { $0 }
        if !messages.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(messages, id: \.self) { message in
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .lineLimit(4)
                        .help(message)
                }
                if status.triggersError != nil {
                    Text(model.triggersPath).font(.caption2).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Button("Otwórz") { model.openTriggersFile() }
                        .controlSize(.small)
                }
            }
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(Color.red.opacity(0.1), in: .rect(cornerRadius: 6))
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
        }
    }
}
