import MapKit
import SwiftUI

/// Mapa do wskazania punktu: kliknięcie ustawia środek, okrąg pokazuje promień.
struct LocationMapPicker: View {
    let latitude: Double
    let longitude: Double
    let radiusMeters: Double
    let onPick: (Double, Double) -> Void
    @State private var position: MapCameraPosition = .automatic

    private var center: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }

    var body: some View {
        MapReader { proxy in
            Map(position: $position) {
                MapCircle(center: center, radius: radiusMeters).foregroundStyle(.blue.opacity(0.18)).stroke(.blue, lineWidth: 2)
                Marker("Środek", coordinate: center)
            }
            .onTapGesture { point in
                if let coordinate = proxy.convert(point, from: .local) { onPick(coordinate.latitude, coordinate.longitude) }
            }
        }
        .clipShape(.rect(cornerRadius: 10))
        .onAppear { position = .region(MKCoordinateRegion(center: center, latitudinalMeters: max(radiusMeters * 4, 2_000), longitudinalMeters: max(radiusMeters * 4, 2_000))) }
    }
}
