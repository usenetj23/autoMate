import SwiftUI

/// Pole liczbowe oparte na tekście: każde naciśnięcie klawisza trafia do modelu, więc zapis i walidacja
/// zawsze widzą to, co jest w polu. Błędny tekst blokuje „Zapisz” przez `validationErrors`.
struct NumericTextField: View {
    let editor: TriggerEditorModel
    let field: NumericField
    var prompt = "0"

    var body: some View {
        TextField(
            field.label,
            text: Binding(
                get: { editor.numericText(field) },
                set: { editor.setNumericText($0, for: field) }),
            prompt: Text(prompt)
        )
        .multilineTextAlignment(.trailing)
    }
}
