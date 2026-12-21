import Darwin
import Foundation

/// Identyfikator folderu w Hazelu: pliki reguł nazywają się `<st_dev>-<i-węzeł folderu>.hazelrules` (zweryfikowane na prawdziwych danych:
/// jeden z folderów testowych miał dokładnie taki numer). Dzięki temu cały eksport da się przypisać do folderów bez zakładek Hazela.
public struct HazelFolderID: Hashable, Sendable {
    public var device: UInt64
    public var inode: UInt64

    public init(device: UInt64, inode: UInt64) { self.device = device; self.inode = inode }

    /// `16777232-975849.hazelrules` → (16777232, 975849); inne nazwy (np. `.hazellocalrulesdb`, `trash-…`) dają `nil`.
    public init?(fileName: String) {
        guard fileName.hasSuffix(".hazelrules") else { return nil }
        let parts = fileName.dropLast(".hazelrules".count).split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 2, let device = UInt64(parts[0]), let inode = UInt64(parts[1]) else { return nil }
        self.init(device: device, inode: inode)
    }
}

/// Odnajduje folder po `(st_dev, st_ino)` przez `fsgetpath(2)`: natychmiast, bez przeszukiwania dysku, także dla folderów głęboko w chmurze.
/// Wynik jest weryfikowany `lstat` (ten sam urządzenie i i-węzeł, to katalog). Folder, którego już nie ma (skasowany, przeniesiony na odłączony
/// dysk), po prostu nie wraca w wyniku.
public struct HazelFolderLocator: Sendable {
    public init() {}

    public func locate(_ wanted: Set<HazelFolderID>) -> [HazelFolderID: String] {
        var found: [HazelFolderID: String] = [:]
        let volumes = Self.mountedFilesystems()
        for id in wanted {
            for var fsid in volumes where UInt64(UInt32(bitPattern: fsid.val.0)) == id.device {
                var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) * 4)
                guard fsgetpath(&buffer, buffer.count, &fsid, id.inode) > 0 else { continue }
                let path = String(cString: buffer)
                var info = stat()
                if lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
                   UInt64(UInt32(bitPattern: info.st_dev)) == id.device, UInt64(info.st_ino) == id.inode {
                    found[id] = path
                    break
                }
            }
        }
        return found
    }

    /// Identyfikatory systemów plików woluminów wewnętrznych. Dysk zewnętrzny po ponownym podłączeniu może dostać inny `st_dev`,
    /// a numer z nazwy pliku Hazela może wtedy należeć do innego dysku z folderem o tym samym i-węźle: takie foldery trafiają
    /// na listę do ręcznego przypisania zamiast pod reguły z cudzego folderu.
    static func mountedFilesystems() -> [fsid_t] {
        var list: UnsafeMutablePointer<statfs>?
        let count = getmntinfo(&list, MNT_NOWAIT)
        guard count > 0, let list else { return [] }
        return (0..<Int(count)).compactMap { index in
            var entry = list[index]
            let mountPoint = withUnsafeBytes(of: &entry.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
            let isInternal = try? URL(fileURLWithPath: mountPoint).resourceValues(forKeys: [.volumeIsInternalKey]).volumeIsInternal
            return isInternal == true ? entry.f_fsid : nil
        }
    }
}

/// Jeden plik reguł z biblioteki Hazela razem z (być może znalezionym) folderem.
public struct HazelLibraryEntry: Equatable, Sendable {
    public var file: URL
    public var id: HazelFolderID
    public var folderPath: String?
}

public enum HazelLibrary {
    /// Domyślne miejsce reguł Hazela.
    public static var defaultDirectory: URL {
        URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Hazel")
    }

    /// Pliki `*.hazelrules` z katalogu (posortowane po nazwie) z próbą wskazania folderów.
    public static func scan(directory: URL = defaultDirectory, locator: HazelFolderLocator = HazelFolderLocator()) -> [HazelLibraryEntry] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
        let items = names.compactMap { name in HazelFolderID(fileName: name).map { (name, $0) } }
        let located = locator.locate(Set(items.map(\.1)))
        return items.map { HazelLibraryEntry(file: directory.appendingPathComponent($0.0), id: $0.1, folderPath: located[$0.1]) }
    }
}
