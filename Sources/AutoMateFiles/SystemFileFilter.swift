import Foundation

/// Co robić z elementem folderu zanim w ogóle zajrzymy do reguł.
public enum FileClassification: Equatable, Sendable {
    /// Zwykły plik do oceny.
    case process
    /// Śmieć systemowy (`.DS_Store`, `._*`, blokady edytorów, placeholdery iCloud): pomijany na stałe, nigdy nie trafia do reguł.
    case ignore
    /// Pobieranie w toku (`.crdownload`, `.download`, `.part`…): pomijany na razie. Po zakończeniu pobrania plik dostaje nową
    /// nazwę i przychodzi jako nowy element, więc nie trzeba go zapamiętywać.
    case inProgress
}

/// Wspólny filtr dla wszystkich ścieżek wykonania (obserwator, podgląd, „Uruchom teraz”): jedna lista, żeby te ścieżki nie
/// dawały różnych wyników.
public enum SystemFileFilter {
    private static let ignoredNames: Set<String> = [
        ".ds_store", "icon\r", ".localized", ".fseventsd", ".spotlight-v100", ".trashes", ".temporaryitems",
        ".documentrevisions-v100", ".appledouble", ".apdisk", ".volumeicon.icns", ".com.apple.timemachine.donotpresent",
    ]
    /// `._plik` (metadane AppleDouble na dyskach nie-APFS), `~$plik` (blokada Office), `.~lock.plik#` (LibreOffice).
    private static let ignoredPrefixes = ["._", "~$", ".~lock."]
    private static let inProgressExtensions: Set<String> = ["crdownload", "download", "part", "partial", "opdownload", "!qb", "aria2"]

    public static func classify(name: String) -> FileClassification {
        let lowered = name.lowercased()
        if ignoredNames.contains(lowered) { return .ignore }
        if ignoredPrefixes.contains(where: { lowered.hasPrefix($0) }) { return .ignore }
        // Placeholder iCloud (`.Nazwa.ext.icloud`): plik nie jest pobrany na dysk, więc nie ma czego oceniać.
        if lowered.hasSuffix(".icloud") { return .ignore }
        let ext = (lowered as NSString).pathExtension
        if inProgressExtensions.contains(ext) { return .inProgress }
        return .process
    }

    /// Czy wchodzić do folderu przy przeglądaniu poddrzewa: pakiety (`.app`, biblioteki) to jeden element, a symlinki do folderów
    /// pomijamy (prowadziłyby poza obserwowany folder albo w pętlę).
    public static func shouldDescend(into snapshot: FileSnapshot) -> Bool {
        snapshot.isDirectory && !snapshot.isPackage && !snapshot.isSymbolicLink
            && classify(name: snapshot.fileName) == .process
    }

    /// Elementy folderu (pliki i foldery) z podfolderami do `depthLimit` poziomów, posortowane; śmieci systemowe pomijane. Ten sam
    /// zasięg co skan silnika, więc wszystko, co go dotyczy (np. `--files-baseline`), widzi te same pliki.
    public static func items(in directory: String, depthLimit: Int, attributes: any FileAttributeReading = SystemFileAttributes()) -> [String] {
        items(in: directory, depth: 0, limit: depthLimit, attributes: attributes)
    }

    private static func items(in directory: String, depth: Int, limit: Int, attributes: any FileAttributeReading) -> [String] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return [] }
        var out: [String] = []
        for name in names.sorted() where classify(name: name) == .process {
            let path = (directory as NSString).appendingPathComponent(name)
            out.append(path)
            if depth < limit, let snapshot = try? attributes.read(path: path), shouldDescend(into: snapshot) {
                out += items(in: path, depth: depth + 1, limit: limit, attributes: attributes)
            }
        }
        return out
    }
}
