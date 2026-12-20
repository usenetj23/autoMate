import SwiftUI

/// Próg baterii dla zdarzeń „powyżej” i „poniżej”; zdarzenia zasilacza go nie potrzebują.
struct PowerEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        Section("Bateria") {
            NumericTextField(editor: editor, field: .batteryThreshold, prompt: "1…99")
        }
    }
}
