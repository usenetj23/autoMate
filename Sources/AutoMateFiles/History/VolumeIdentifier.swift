import Foundation

/// Trwały numer woluminu dla `FileIdentity.device`.
///
/// `st_dev` tego samego dysku zmienia się między uruchomieniami systemu (po aktualizacji i restarcie ten sam wolumen miał kolejno 16777232,
/// 16777233, 16777234 i 16777230), więc tożsamość `(st_dev, inode)` zapisana w bazie przestawała pasować do tych samych plików i reguły
/// „po dacie ostatniego dopasowania” widziały wszystkie stare pliki jako nowe. UUID woluminu jest trwały, więc z niego wyprowadzamy numer.
public enum VolumeIdentifier {
    /// Bit 62 odróżnia numer wyprowadzony z UUID od surowego `st_dev` (te są małe), który zostaje tylko dla woluminów bez UUID.
    private static let marker: UInt64 = 1 << 62
    private static let cache = NSLock()
    nonisolated(unsafe) private static var byRawDevice: [Int64: Int64] = [:]

    /// FNV-1a 64 z tekstu UUID (bez rozróżniania wielkości liter), zawsze dodatni i z ustawionym bitem 62.
    public static func stableID(forVolumeUUID uuid: String) -> Int64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in uuid.uppercased().utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return Int64(bitPattern: (hash & 0x3FFF_FFFF_FFFF_FFFF) | marker)
    }

    /// Po podłączeniu lub odłączeniu dysku: system może dać ten sam `st_dev` innemu woluminowi, a stary wpis przypisałby jego
    /// plikom tożsamość (i dopasowania reguł) poprzedniego dysku.
    public static func forgetMountedDevices() {
        cache.withLock { byRawDevice.removeAll() }
    }

    /// Numer do zapisu w `FileIdentity` dla pliku na urządzeniu `rawDevice` (`st_dev`). Bez UUID woluminu zostaje surowy `st_dev`.
    static func stableDevice(rawDevice: Int64, path: String) -> Int64 {
        if let known = cache.withLock({ byRawDevice[rawDevice] }) { return known }
        guard let uuid = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString else {
            return rawDevice
        }
        let stable = stableID(forVolumeUUID: uuid)
        cache.withLock { byRawDevice[rawDevice] = stable }
        return stable
    }

    /// Surowy `st_dev` → trwały numer dla wszystkich dziś zamontowanych woluminów (do jednorazowego przepisania starej bazy).
    static func mountedDeviceMap() -> [Int64: Int64] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey], options: []) ?? []
        var map: [Int64: Int64] = [:]
        for url in urls {
            var status = stat()
            guard stat(url.path, &status) == 0,
                  let uuid = try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString else { continue }
            map[Int64(status.st_dev)] = stableID(forVolumeUUID: uuid)
        }
        return map
    }
}
