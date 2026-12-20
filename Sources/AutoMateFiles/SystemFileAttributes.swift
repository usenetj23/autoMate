import CoreServices
import Foundation
import UniformTypeIdentifiers

/// Odczyt atrybutów z systemu plików przez API `URL` (bez surowego `getattrlist`, które przy niewyrównanych danych potrafiło
/// wywracać proces), Spotlight (data ostatniego otwarcia) i atrybuty rozszerzone (komentarz Findera, adres pobrania).
/// Bez testów na atrapach: testy używają prawdziwych plików w katalogu tymczasowym.
public struct SystemFileAttributes: FileAttributeReading {
    /// Atrybuty rozszerzone to małe listy właściwości; większe uznajemy za uszkodzone zamiast czytać do pamięci.
    static let maxExtendedAttributeSize = 1_048_576
    static let commentKey = "com.apple.metadata:kMDItemFinderComment"
    static let whereFromsKey = "com.apple.metadata:kMDItemWhereFroms"

    public init() {}

    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .contentTypeKey, .localizedTypeDescriptionKey, .fileSizeKey,
        .addedToDirectoryDateKey, .creationDateKey, .contentModificationDateKey, .tagNamesKey, .labelNumberKey, .isUserImmutableKey,
    ]

    public func read(path: String) throws -> FileSnapshot {
        let url = URL(fileURLWithPath: path)
        // Symlinku nie podążamy: atrybuty dotyczą samego linku (filtr plików pomija symlinki do folderów).
        var status = stat()
        if lstat(path, &status) != 0 {
            let code = errno
            // Brak pliku (także składnik ścieżki, który nie jest katalogiem) to co innego niż brak dostępu.
            if code == ENOENT || code == ENOTDIR { throw FileAttributeError.notFound(path) }
            throw FileAttributeError.unreadable(path, String(cString: strerror(code)))
        }
        let values: URLResourceValues
        do { values = try url.resourceValues(forKeys: Self.keys) } catch {
            throw FileAttributeError.unreadable(path, error.localizedDescription)
        }
        let isDirectory = values.isDirectory ?? false
        var contentTypes: Set<String> = []
        if let type = values.contentType {
            contentTypes = Set(type.supertypes.map(\.identifier))
            contentTypes.insert(type.identifier)
        }
        var snapshot = FileSnapshot(
            path: path, isDirectory: isDirectory, isPackage: values.isPackage ?? false,
            isSymbolicLink: values.isSymbolicLink ?? false, contentTypes: contentTypes,
            kindDescription: values.localizedTypeDescription,
            size: isDirectory ? nil : values.fileSize.map(Int64.init),
            dateAdded: values.addedToDirectoryDate, dateCreated: values.creationDate, dateModified: values.contentModificationDate,
            dateLastOpened: Self.lastOpened(url), tags: values.tagNames ?? [], colorLabel: values.labelNumber ?? 0,
            comment: Self.stringAttribute(Self.commentKey, at: path), isLocked: values.isUserImmutable ?? false,
            sourceURLs: Self.stringListAttribute(Self.whereFromsKey, at: path))
        if !isDirectory, contentTypes.contains("public.image") { snapshot.dateTaken = EXIFDate.read(at: url); snapshot.gps = EXIFGPS.read(at: url) }
        if isDirectory, !(values.isPackage ?? false) {
            snapshot.itemCount = (try? FileManager.default.contentsOfDirectory(atPath: path))?.filter { SystemFileFilter.classify(name: $0) != .ignore }.count
        }
        return snapshot
    }

    /// Data ostatniego otwarcia z indeksu Spotlight (`kMDItemLastUsedDate`); `nil`, gdy plik nie jest zaindeksowany albo
    /// nigdy nie był otwarty.
    static func lastOpened(_ url: URL) -> Date? {
        guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    // MARK: - Atrybuty rozszerzone

    /// Surowa wartość atrybutu rozszerzonego (bez podążania za symlinkiem); `nil`, gdy jej nie ma albo jest za duża.
    static func extendedAttribute(_ name: String, at path: String) -> Data? {
        let size = getxattr(path, name, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0, size <= maxExtendedAttributeSize else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes { getxattr(path, name, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        return read == size ? data : nil
    }

    static func stringAttribute(_ name: String, at path: String) -> String? {
        guard let data = extendedAttribute(name, at: path),
              let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? String,
              !value.isEmpty else { return nil }
        return value
    }

    static func stringListAttribute(_ name: String, at path: String) -> [String] {
        guard let data = extendedAttribute(name, at: path),
              let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [Any] else { return [] }
        return value.compactMap { $0 as? String }
    }
}
