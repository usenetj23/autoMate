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
                Text(service.kind == .openai
                 ? L("Po kliknięciu funkcji AI program wyśle do wskazanego przez Ciebie serwera Twój opis. Serwer może być na innym komputerze albo w internecie.")
                 : L("Po kliknięciu funkcji AI Twój opis trafi do modelu Apple na tym Macu; nic nie wychodzi do internetu."))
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
                .infoTip(L("Główny wyłącznik funkcji AI, domyślnie wyłączony. Przy pierwszym włączeniu program poprosi o potwierdzenie; wyłączenie przerywa trwające zapytanie."))
            Text("Dziś: autor skryptów akcji (opis → skrypt do obejrzenia). Funkcje działają tylko po kliknięciu, a bez tego przełącznika program niczego nie wysyła.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if enabled {
            Section("Model") {
                Picker("Dostawca", selection: Binding(get: { service.kind.rawValue }, set: { providerRaw = $0 })) {
                    Text("Model Apple na urządzeniu").tag(AIProviderKind.apple.rawValue)
                    Text("Serwer zgodny z API OpenAI").tag(AIProviderKind.openai.rawValue)
                }
                .infoTip(L("Skąd pochodzi model. Model Apple działa na tym Macu bez serwera i klucza (wymaga macOS 26 i włączonego Apple Intelligence). Serwer zgodny z API OpenAI to np. LM Studio, Ollama albo usługa w internecie: podajesz wtedy jego adres i model."))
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
                    .infoTip(L("Adres bazowy API serwera, razem z końcówką /v1, np. http://localhost:1234/v1 dla LM Studio. Serwer na tym Macu lub w sieci domowej może mieć http, każdy inny musi mieć https."))
                if case .success(let parsed) = AIEndpoint.parse(endpoint), parsed.locality == .remote {
                    Label("Serwer poza tym Macem: opis i poprawiany skrypt (z wpisanymi w nim ścieżkami) trafią do jego operatora.", systemImage: "network")
                        .font(.caption).foregroundStyle(.orange)
                }
                TextField("Nazwa modelu", text: $model, prompt: Text(verbatim: "llama3.1:8b"))
                    .infoTip(L("Identyfikator modelu dokładnie tak, jak podaje go serwer, np. llama3.1:8b. Nie znasz go: kliknij „Pobierz listę modeli” i wybierz z listy."))
                if !models.isEmpty {
                    Picker("Dostępne modele", selection: $model) { ForEach(models, id: \.self) { Text($0).tag($0) } }
                        .infoTip(L("Modele zgłoszone przez serwer. Wybór wpisuje nazwę do pola „Nazwa modelu”."))
                }
                // Zapis od razu: napis „Klucz jest zapisany w Pęku kluczy” ma być prawdą także, gdy ktoś wklei klucz i zamknie program.
                SecureField("Klucz API (opcjonalny)", text: Binding(get: { apiKey }, set: { apiKey = $0; keyEdited = true; commitKey() }),
                            prompt: Text("wklej klucz, jeśli serwer go wymaga"))
                    .onSubmit(commitKey)
                    .infoTip(L("Klucz dostępu, jeśli serwer go wymaga (usługi w internecie zwykle tak, serwery lokalne zwykle nie). Wklej go; od razu zapisuje się w Pęku kluczy macOS. Wyczyść pole, żeby go usunąć."))
                Text(apiKey.isEmpty ? "Bez klucza (zwykle tak jest przy lokalnym serwerze)." : "Klucz jest zapisany w Pęku kluczy.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Adresy lokalne mogą używać http, zdalne muszą https. Klucz przez http trafia tylko do tego Maca albo na adres IP w sieci lokalnej. Serwer nie może przekierować zapytania w inne miejsce.")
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
                Text("Do modelu trafia Twój opis i język skryptu, a przy „Popraw skrypt” także cały poprawiany skrypt (z tym, co w nim wpisałeś, np. ścieżkami). Nigdy nazwy ani treść przetwarzanych plików. Odpowiedź może być błędna, dlatego skrypt zawsze wymaga Twojego zatwierdzenia, a ryzykowne konstrukcje są wypisane przed zapisem.")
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
