import AutoMateTriggers
import SwiftUI

/// Opcjonalne czytanie tekstu na głos (`say`): szablon z tokenami, głos i wyjście audio (np. słuchawki zamiast głośników).
struct SpeakSection: View {
    let editor: TriggerEditorModel
    let scope: ActionScope
    var compact = false

    private var template: SpeakTemplate? { editor.speak(scope) }

    private var isOn: Binding<Bool> {
        Binding(get: { template != nil }, set: { editor.setSpeak($0 ? editor.defaultSpeak : nil, scope: scope) })
    }

    private var text: Binding<String> {
        Binding(get: { template?.text ?? "" }, set: { editor.setSpeakText($0, scope: scope) })
    }

    private var voice: Binding<String?> {
        Binding(get: { template?.voice }, set: { editor.setSpeakVoice($0, scope: scope) })
    }

    private var device: Binding<String?> {
        Binding(
            get: { template?.device?.id },
            set: { id in editor.setSpeakDevice(id.map { id in editor.speechOutputs.first { $0.id == id } ?? template?.device ?? NamedRef(id: id, name: id) }, scope: scope) })
    }

    var body: some View {
        Group {
            if compact { fields } else { Section("Czytanie na głos") { fields } }
        }
        .task(id: template != nil) { if template != nil, !editor.speechChoicesLoaded { await editor.loadSpeechChoices() } }
    }

    @ViewBuilder private var fields: some View {
        Toggle(compact ? "Czytaj na głos" : "Przeczytaj na głos", isOn: isOn)
        if let template {
            TextField("Tekst", text: text, axis: .vertical)
            Picker("Głos", selection: voice) {
                Text("Domyślny systemowy").tag(String?.none)
                if let current = template.voice, !editor.speechVoices.contains(where: { $0.id == current }) {
                    Text("\(current) (niedostępny)").tag(String?.some(current))
                }
                ForEach(editor.speechVoices, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
            }
            Picker("Wyjście audio", selection: device) {
                Text("Domyślne wyjście systemu").tag(String?.none)
                if let current = template.device, !editor.speechOutputs.contains(where: { $0.id == current.id }) {
                    Text("\(current.name) (niepodłączone)").tag(String?.some(current.id))
                }
                ForEach(editor.speechOutputs, id: \.id) { Text($0.name).tag(String?.some($0.id)) }
            }
            if editor.isSpeakDeviceMissing(scope: scope) {
                Text("Wybrane wyjście jest teraz niedostępne. Gdy tak będzie w chwili zdarzenia, nic nie zostanie przeczytane (treść nie trafi na głośniki).")
                    .font(.callout).foregroundStyle(.orange)
            }
            if !compact {
                Text("Tokeny: {event}, {detail}, {item}, {trigger}. Tekst jest skracany do 400 znaków, a komendy osadzone w mowie są wyłączone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
