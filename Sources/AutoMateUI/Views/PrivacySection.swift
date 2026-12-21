import AutoMateCore
import AutoMateFiles
import SwiftUI

/// Prywatność: funkcje, które wysyłają dane poza Maca, są domyślnie wyłączone i włącza się je tu świadomie.
struct PrivacySection: View {
    @AppStorage(SystemPlaceNamer.enabledKey) private var geocoding = false
    @State private var confirming = false

    var body: some View {
        Section {
            Toggle("Nazwy miejsc zdjęć (miasto, region, kraj)", isOn: Binding(
                get: { geocoding },
                set: { on in if on { confirming = true } else { geocoding = false } }))
                .infoTip(L("Zamienia współrzędne GPS zdjęć na nazwę miejscowości, regionu i kraju dla reguł plikowych. Domyślnie wyłączone; włączenie wymaga potwierdzenia, bo współrzędne trafiają do Apple."))
        } header: {
            Text("Prywatność")
        } footer: {
            Text("Pozwala używać w regułach nazw miejscowości ze współrzędnych GPS zdjęć ({gps.city}, {gps.country}, warunek „Nazwa miejsca zdjęcia”). Współrzędne (zaokrąglone do ok. 1 km) są wtedy wysyłane do usługi Apple; wyniki są buforowane w pamięci. Wyłączone: reguły z nazwami miejsc nie dopasowują zdjęć. Reguły po współrzędnych i promieniu działają zawsze lokalnie.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .alert("Włączyć nazwy miejsc zdjęć?", isPresented: $confirming) {
            Button("Włącz") { geocoding = true }
            Button("Anuluj", role: .cancel) {}
        } message: {
            Text("Współrzędne GPS zdjęć, które przetwarzają reguły używające nazw miejsc, zostaną wysłane do usługi Apple, żeby zamienić je na nazwę miejscowości.")
        }
    }
}
