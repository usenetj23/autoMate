import CryptoKit
import Foundation

/// Wyszukuje w folderze plik o **identycznej treści** (ten sam rozmiar i skrót SHA-256). Tanie przefiltrowanie po rozmiarze, dopiero potem
/// skrót; porównywane są tylko zwykłe pliki bezpośrednio w folderze.
public enum FileDuplicateFinder {
    public static func find(_ source: String, inFolder folder: String) -> String? {
        let fm = FileManager.default
        guard let sourceSize = size(source), sourceSize > 0, let names = try? fm.contentsOfDirectory(atPath: folder) else { return nil }
        var sourceHash: String?
        let sourceIdentity = FileIdentity.of(path: source)
        for name in names.sorted() {
            let candidate = folder + "/" + name
            // Ten sam plik pod inną pisownią ścieżki (wielkość liter, dowiązanie) nie jest swoim duplikatem.
            if candidate == source || size(candidate) != sourceSize || (sourceIdentity != nil && FileIdentity.of(path: candidate) == sourceIdentity) { continue }
            sourceHash = sourceHash ?? hash(source)
            if let sourceHash, hash(candidate) == sourceHash { return candidate }
        }
        return nil
    }

    private static func size(_ path: String) -> Int? {
        var info = stat()
        guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return Int(info.st_size)
    }

    private static func hash(_ path: String) -> String? {
        guard !DatalessFile.isDataless(path), let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try? handle.read(upToCount: 1_048_576), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
