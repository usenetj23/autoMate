import MapKit
import SwiftUI

/// Mapa wyzwalacza „Miejsce”: kliknięcie ustawia środek, okrąg pokazuje promień. Kafelki mapy pobiera system (wymaga sieci);
/// bez nich współrzędne nadal można wpisać ręcznie.
struct PlaceMap: View {
    let editor: TriggerEditorModel
    @State private var position: MapCameraPosition = .automatic

    private var center: CLLocationCoordinate2D? {
        let region = editor.placeRegion
        guard !(region.latitude == 0 && region.longitude == 0) else { return nil }
        return CLLocationCoordinate2D(latitude: region.latitude, longitude: region.longitude)
    }

    var body: some View {
        MapReader { proxy in
            Map(position: $position) {
                if let center {
                    MapCircle(center: center, radius: CLLocationDistance(editor.placeRegion.radius))
                        .foregroundStyle(.blue.opacity(0.18))
                        .stroke(.blue, lineWidth: 2)
                    Marker("Środek", coordinate: center)
                }
            }
            .onTapGesture { point in
                if let coordinate = proxy.convert(point, from: .local) {
                    editor.setPlaceCenter(latitude: coordinate.latitude, longitude: coordinate.longitude)
                }
            }
        }
        .frame(height: 260)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(alignment: .topLeading) {
            if center == nil {
                Text("Kliknij mapę, żeby ustawić środek")
                    .font(.caption).padding(6).background(.regularMaterial, in: .rect(cornerRadius: 6)).padding(8)
            }
        }
        .onAppear { recenter() }
        .onChange(of: editor.placeRegion) { recenter() }
    }

    /// Kamera pokazuje okrąg z zapasem; bez środka ostatnia znana lokalizacja albo widok na Polskę.
    private func recenter() {
        let region = editor.placeRegion
        if let center {
            let span = max(Double(region.radius) * 5, 1_500)
            position = .region(MKCoordinateRegion(center: center, latitudinalMeters: span, longitudinalMeters: span))
        } else if let known = editor.knownCoordinate {
            position = .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: known.latitude, longitude: known.longitude),
                latitudinalMeters: 20_000, longitudinalMeters: 20_000))
        } else {
            position = .region(MKCoordinateRegion(
                center: CLLocationCoordinate2D(latitude: 52, longitude: 19.5), latitudinalMeters: 900_000, longitudinalMeters: 900_000))
        }
    }
}
