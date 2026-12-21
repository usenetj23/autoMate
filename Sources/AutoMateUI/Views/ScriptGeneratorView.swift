import AutoMateCore
import AutoMateAI
import AutoMateFiles
import SwiftUI

/// Arkusz „Napisz skrypt z opisu”: model proponuje skrypt, Ty go oglądasz (z listą ryzykownych konstrukcji) i dopiero wstawiasz.
struct ScriptGeneratorView: View {
    let language: ScriptLanguage
    /// Istniejący skrypt do poprawienia (np. z importu z Hazela); `nil` = pisanie od zera z opisu.
    var existing: String? = nil
    /// Notatka reguły (np. powód „do poprawki” z importu), przekazywana modelowi jako kontekst.
    var note: String? = nil
    let insert: (String) -> Void
    let close: () -> Void
    @State private var service = AIService.shared
    @State private var description = ""
    @State private var script = ""
    @State private var error: String?

    private var authorLanguage: ScriptAuthor.Language {
        switch language { case .shell: .shell; case .appleScript: .appleScript; case .javaScript: .javaScript }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(existing == nil ? "Napisz skrypt z opisu" : "Popraw skrypt (AI)").font(.title3.bold())
            if let existing, script.isEmpty {
                Text("Model dostosuje ten skrypt do tego, jak autoMate go uruchamia (plik jako argument, bez wywołań z innej aplikacji). Cały skrypt poniżej zostanie wysłany do modelu. Dostaniesz propozycję do obejrzenia.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(existing).font(.system(.caption, design: .monospaced)).lineLimit(6).padding(6).frame(maxWidth: .infinity, alignment: .leading).themedSurface(cornerRadius: 6)
            }
            if !service.isEnabled {
                Label("Funkcje AI są wyłączone (Ustawienia → AI).", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
            TextEditor(text: $description).frame(height: 70).border(.separator)
                .infoTip(L("Opisz zwykłymi słowami, co skrypt ma zrobić z plikiem, np. „zmniejsz zdjęcie do 1600 px szerokości”. Model zaproponuje skrypt, który obejrzysz i poprawisz przed wstawieniem."))
            HStack {
                Button(existing == nil ? "Wygeneruj" : "Popraw") { Task { await generate() } }
                    .disabled(!service.isEnabled || service.isBusy || description.trimmingCharacters(in: .whitespaces).isEmpty)
                if service.isBusy { ProgressView().controlSize(.small); Button("Przerwij") { service.cancel() } }
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
            if !script.isEmpty {
                CodeEditor(text: $script, language: language).frame(minHeight: 140)
                let risks = ScriptAuthor.risks(in: script, language: authorLanguage)
                if !risks.isEmpty {
                    Label("Obejrzyj uważnie: \(risks.joined(separator: ", "))", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("To propozycja modelu, może być błędna. Skrypt nie zostanie uruchomiony, dopóki sam nie włączysz reguły (podgląd go nie uruchamia).")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Anuluj", action: close)
                Button("Wstaw do akcji") { insert(script); close() }.buttonStyle(.themedPrimary).disabled(script.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 560, height: 520)
        .themedSheet()
        .onAppear {
            if existing != nil, description.isEmpty {
                description = L("Dostosuj ten skrypt do autoMate: plik jest pierwszym argumentem (`on run argv`), zachowaj to, co robi, usuń elementy specyficzne dla innej aplikacji.")
            }
        }
    }

    private func generate() async {
        error = nil
        do {
            let request = existing.map { ScriptAuthor.adaptPrompt(script: $0, language: authorLanguage, note: note, instruction: description) }
                ?? ScriptAuthor.prompt(description: description, language: authorLanguage)
            let answer = try await service.run(request)
            script = ScriptAuthor.clean(answer)
        } catch let e as AIError { error = e.message } catch let other { error = other.localizedDescription }
    }
}
