import AutoMateCore
import SwiftUI

/// Próg baterii dla zdarzeń „powyżej” i „poniżej”; zdarzenia zasilacza go nie potrzebują.
struct PowerEditorSection: View {
    let editor: TriggerEditorModel

    var body: some View {
        Section("Bateria") {
            NumericTextField(editor: editor, field: .batteryThreshold, prompt: "1…99")
                .infoTip(L("Poziom naładowania w procentach, od 1 do 99, np. 20. „Bateria poniżej” przychodzi, gdy poziom spadnie poniżej progu, a „powyżej”, gdy go przekroczy; zdarzenia zasilacza progu nie potrzebują."))
        }
    }
}
