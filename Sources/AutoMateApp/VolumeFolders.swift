import AutoMateCore
import AutoMateFiles
import Foundation

/// Foldery dla silnika po rozstrzygnięciu dysków (wspólne dla hosta w demonie i dla poleceń `--files-*`).
///
/// Folder na dysku odmontowanym albo **obcym** (inny UUID pod znaną nazwą) nie trafia do silnika i dostaje status niedostępności;
/// folder na dysku zamontowanym pod zmienioną nazwą (`Dysk 1`) idzie pod nową ścieżką, z tym samym identyfikatorem. UUID dysku
/// napotkanego po raz pierwszy jest zapamiętywany (pierwsza tożsamość wygrywa).
struct VolumeFolders {
    var folders: [WatchedFolder] = []
    var unavailable: [UUID: String] = [:]

    static func resolve(
        _ input: [WatchedFolder], listing: any VolumeListing, identities: VolumeIdentityStore?
    ) -> VolumeFolders {
        let mounted = listing.mountedVolumes()
        let resolver = VolumeResolver(listing: listing, knownIdentities: identities?.load() ?? [:])
        var out = VolumeFolders()
        for folder in input {
            switch resolver.resolve(folder.path) {
            case .notOnVolume:
                out.folders.append(folder)
            case .available(let path):
                remember(volumeUnder: path, in: mounted, identities)
                out.folders.append(folder)
            case .relocated(_, let to):
                var moved = folder
                moved.path = to
                out.folders.append(moved)
            case .unmounted(let name):
                out.unavailable[folder.id] = L("dysk niezamontowany: \(name)")
            }
        }
        return out
    }

    private static func remember(volumeUnder path: String, in mounted: [MountedVolume], _ identities: VolumeIdentityStore?) {
        guard let identities, let name = VolumeResolver.diskName(in: path),
              let volume = mounted.first(where: { $0.mountPoint == "/Volumes/" + name }) ?? mounted.first(where: { $0.name == name }),
              let uuid = volume.uuid else { return }
        _ = try? identities.remember(name: name, uuid: uuid)
    }
}
