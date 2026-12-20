import Foundation

/// Zamontowany wolumin: nazwa, punkt montowania i UUID (gdy system go podaje).
public struct MountedVolume: Equatable, Sendable {
    public var name: String
    public var mountPoint: String
    public var uuid: String?

    public init(name: String, mountPoint: String, uuid: String?) {
        self.name = name
        self.mountPoint = mountPoint
        self.uuid = uuid
    }
}

/// Lista zamontowanych woluminów (w testach podstawiana, w produkcji systemowa).
public protocol VolumeListing: Sendable {
    func mountedVolumes() -> [MountedVolume]
}

/// Systemowa lista przez `FileManager`; nie rzuca i nie zwraca wpisu z pustą nazwą.
public struct SystemVolumeListing: VolumeListing {
    public init() {}

    public func mountedVolumes() -> [MountedVolume] {
        guard let urls = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeNameKey, .volumeUUIDStringKey], options: []
        ) else { return [] }
        return urls.map { url in
            let values = try? url.resourceValues(forKeys: [.volumeNameKey, .volumeUUIDStringKey])
            var name = values?.volumeName
            if name?.isEmpty != false {
                name = url.path == "/" ? "Macintosh HD" : (url.path as NSString).lastPathComponent
            }
            return MountedVolume(name: name ?? "", mountPoint: url.path, uuid: values?.volumeUUIDString)
        }
    }
}

/// Wynik sprawdzenia ścieżki na woluminie.
public enum VolumeResolution: Equatable, Sendable {
    /// Ścieżka w ogóle nie leży pod `/Volumes/<nazwa>…`.
    case notOnVolume(String)
    /// Dysk jest na miejscu i to na pewno ten sam (albo nie mamy co porównywać).
    case available(String)
    /// Ten sam dysk system zamontował pod zmienioną nazwą (`<nazwa> <liczba>` albo `<nazwa>-<liczba>`).
    case relocated(from: String, to: String)
    /// Dysku nie ma albo pod znaną nazwą siedzi obce urządzenie.
    case unmounted(volumeName: String)
}

/// Nazwa dysku, gdy ścieżka leży pod `/Volumes/<nazwa>…`; `nil` dla `/Volumes`, `/Volumesnope` i ścieżek względnych.
func volumeDiskName(in path: String) -> String? {
    let prefix = "/Volumes/"
    guard path.hasPrefix(prefix) else { return nil }
    let name = path.dropFirst(prefix.count).prefix { $0 != "/" }
    return name.isEmpty ? nil : String(name)
}

/// Rozstrzyga, czy ścieżka na woluminie jest bezpieczna do użycia: tylko z dowodem tożsamości (UUID)
/// podąża za dyskiem pod zmienioną nazwą, a obcy dysk pod znaną nazwą nigdy nie jest zaufany.
public struct VolumeResolver: Sendable {
    private let listing: any VolumeListing
    private let knownIdentities: [String: String]

    /// Nazwa dysku, gdy ścieżka leży pod `/Volumes/<nazwa>…`; `nil` w pozostałych przypadkach.
    public static func diskName(in path: String) -> String? { volumeDiskName(in: path) }

    public init(listing: any VolumeListing, knownIdentities: [String: String]) {
        self.listing = listing
        self.knownIdentities = knownIdentities
    }

    public func resolve(_ path: String) -> VolumeResolution {
        guard let disk = volumeDiskName(in: path) else { return .notOnVolume(path) }
        let volumes = listing.mountedVolumes()
        if let direct = directVolume(named: disk, in: volumes) {
            return decisionForDirect(disk: disk, path: path, volume: direct)
        }
        return decisionForRelocated(disk: disk, path: path, in: volumes)
    }

    /// Dokładny punkt montowania ma pierwszeństwo przed dopasowaniem po samej nazwie.
    private func directVolume(named disk: String, in volumes: [MountedVolume]) -> MountedVolume? {
        let mount = "/Volumes/" + disk
        if let exact = volumes.first(where: { $0.mountPoint == mount }) { return exact }
        return volumes.first(where: { $0.name == disk })
    }

    private func decisionForDirect(disk: String, path: String, volume: MountedVolume) -> VolumeResolution {
        // znana tożsamość + dysk, który UUID nie podaje (inny nośnik, udział sieciowy o tej nazwie): nie ufamy, bo nie da się go potwierdzić
        if let known = knownIdentities[disk], volume.uuid != known {
            return .unmounted(volumeName: disk)
        }
        return .available(path)
    }

    private func decisionForRelocated(disk: String, path: String, in volumes: [MountedVolume]) -> VolumeResolution {
        guard let known = knownIdentities[disk], let mount = relocatedMount(named: disk, known: known, in: volumes) else {
            return .unmounted(volumeName: disk)
        }
        let rest = path.dropFirst(("/Volumes/" + disk).count)
        return .relocated(from: path, to: mount + rest)
    }

    /// Szuka woluminu zamontowanego pod `<nazwa> <liczba>` albo `<nazwa>-<liczba>`; tylko ten z tym samym UUID jest dowodem.
    private func relocatedMount(named disk: String, known: String, in volumes: [MountedVolume]) -> String? {
        let prefix = "/Volumes/" + disk
        var best: (number: Int, mount: String)?
        for volume in volumes where volume.uuid == known && volume.mountPoint.hasPrefix(prefix) {
            let suffix = volume.mountPoint.dropFirst(prefix.count)
            guard let separator = suffix.first, separator == " " || separator == "-" else { continue }
            let digits = suffix.dropFirst()
            guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let number = Int(digits) else { continue }
            if let current = best, current.number <= number { continue }
            best = (number, volume.mountPoint)
        }
        return best?.mount
    }
}
