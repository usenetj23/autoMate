import AutoMateCore
import AutoMateAI
import SwiftUI

/// Opcjonalne funkcje AI: domyślnie wyłączone. Tu wybierasz serwer (lokalny albo zdalny przez https), na którym działa model.
struct AIPane: View {
    @AppStorage(AIKeys.enabled) private var enabled = false
    @AppStorage(AIKeys.provider) private var providerRaw = ""
    @AppStorage(AIKeys.endpoint) private var endpoint = ""
    @AppStorage(AIKeys.model) private var model = ""
    @AppStorage(AIKeys.noticeShown) private var noticeShown = false
    @State private var service = AIService.shared
    @State private var apiKey = ""
    @State private var keyEdited = false
    @State private var models: [String] = []
    @State private var note = ""
    @State private var noteIsError = false
    @State private var showNotice = false

    var body: some View {
        Group { content }
            .onAppear { apiKey = KeychainStore.read(account: AIKeys.keychainAccount) ?? "" }
            .onDisappear(perform: commitKey)
            .alert("Włączyć funkcje AI?", isPresented: $showNotice) {
                Button("Włącz") { noticeShown = true; enabled = true }
                Button("Anuluj", role: .cancel) {}
            } message: {
                Text("Po kliknięciu funkcji AI program wyśle do wskazanego przez Ciebie serwera Twój opis. Serwer może być na innym komputerze albo w internecie.")
            }
    }

    @ViewBuilder private var content: some View {
        Section {
            Toggle("Włącz funkcje AI", isOn: Binding(
                get: { enabled },
                set: { on in
                    if on, !noticeShown { showNotice = true } else { enabled = on }
                    if !on { service.cancel() }
                }))
            Text("Dziś: autor skryptów akcji (opis → skrypt do obejrzenia). Funkcje działają tylko po kliknięciu, a bez tego przełącznika program niczego nie wysyła.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if enabled {
            Section("Model") {
                Picker("Dostawca", selection: Binding(get: { service.kind.rawValue }, set: { providerRaw = $0 })) {
                    Text("Model Apple na urządzeniu").tag(AIProviderKind.apple.rawValue)
                    Text("Serwer zgodny z API OpenAI").tag(AIProviderKind.openai.rawValue)
                }
                if service.kind == .apple {
                    if let reason = AppleOnDeviceProvider.unavailableReason() {
                        Label(reason, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    } else {
                        Label("Model na urządzeniu jest gotowy: bez serwera i klucza, nic nie opuszcza Maca.", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                    }
                }
            }
            if service.kind == .openai {
            Section("Serwer zgodny z API OpenAI") {
                TextField("Adres serwera", text: $endpoint, prompt: Text(verbatim: "http://localhost:1234/v1"))
                TextField("Nazwa modelu", text: $model, prompt: Text(verbatim: "llama3.1:8b"))
                if !models.isEmpty {
                    Picker("Dostępne modele", selection: $model) { ForEach(models, id: \.self) { Text($0).tag($0) } }
                }
                SecureField("Klucz API (opcjonalny)", text: Binding(get: { apiKey }, set: { apiKey = $0; keyEdited = true }),
                            prompt: Text("wklej klucz, jeśli serwer go wymaga"))
                    .onSubmit(commitKey)
                Text(apiKey.isEmpty ? "Bez klucza (zwykle tak jest przy lokalnym serwerze)." : "Klucz jest zapisany w Pęku kluczy.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Adresy lokalne mogą używać http, zdalne muszą https. Serwer nie może przekierować zapytania w inne miejsce.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Pobierz listę modeli") { Task { await loadModels() } }.disabled(service.isBusy)
                    if service.isBusy { Button("Przerwij") { service.cancel() } }
                }
                .controlSize(.small)
                if !note.isEmpty { Text(note).font(.caption).foregroundStyle(noteIsError ? Color.orange : Color.secondary) }
            }
            }
            Section {
                Text("Do modelu trafia wyłącznie Twój opis i język skryptu. Nigdy ścieżki, nazwy plików ani ich treść. Odpowiedź może być błędna, dlatego skrypt zawsze wymaga Twojego zatwierdzenia, a ryzykowne konstrukcje są wypisane przed zapisem.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func commitKey() {
        guard keyEdited else { return }
        keyEdited = false
        if apiKey.isEmpty { KeychainStore.delete(account: AIKeys.keychainAccount) } else { KeychainStore.save(apiKey, account: AIKeys.keychainAccount) }
    }

    private func loadModels() async {
        commitKey()
        do {
            models = try await service.listModels()
            note = models.isEmpty ? L("Serwer nie zgłosił żadnych modeli.") : L("Znaleziono modeli: \(models.count).")
            noteIsError = models.isEmpty
        } catch let error as AIError {
            note = error.message; noteIsError = true
        } catch {
            note = error.localizedDescription; noteIsError = true
        }
    }
}
