import Foundation

/// Operacje na systemie plików, których potrzebują akcje. Za protokołem, żeby wykonawcę dało się testować na atrapie
/// (np. wymuszając błąd w środku partii); produkcyjnie `LiveFileOperations` na `FileManager`.
public protocol FileOperating: Sendable {
    /// Czy ścieżka jest zajęta (także przez zerwany symlink: `lstat`, nie `fileExists`).
    func exists(_ path: String) -> Bool
    func createDirectory(_ path: String) throws
    /// Przenosi; **nigdy nie nadpisuje** (błąd, gdy cel istnieje). Między dyskami kopiuje i kasuje źródło.
    func move(_ source: String, to destination: String) throws
    func copy(_ source: String, to destination: String) throws
    /// Do Kosza (odzyskiwalne); zwraca ścieżkę elementu w Koszu.
    func trash(_ path: String) throws -> String
    /// Usuwa element bez możliwości odzyskania. Wołać wyłącznie po sprawdzeniu, że leży w Koszu.
    func deletePermanently(_ path: String) throws
    func tags(at path: String) -> [String]
    func setTags(_ tags: [String], at path: String) throws
    func colorLabel(at path: String) -> Int
    func setColorLabel(_ label: Int, at path: String) throws
    func identity(of path: String) -> FileIdentity?
    /// Czy folder jest pusty (do sprzątania po nieudanym rozpakowaniu).
    func isEmptyDirectory(_ path: String) -> Bool
    /// Usuwa pusty folder utworzony przez nas; nigdy niepusty.
    func removeEmptyDirectory(_ path: String) throws
}

public struct LiveFileOperations: FileOperating {
    public init() {}

    public func exists(_ path: String) -> Bool {
        var status = stat()
        return lstat(path, &status) == 0
    }

    public func createDirectory(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    public func move(_ source: String, to destination: String) throws {
        // `moveItem` odmawia, gdy cel istnieje, ale sprawdzamy sami: komunikat jest czytelny i nie zależy od systemu.
        if exists(destination) {
            // ten sam plik pod inną pisownią (np. `IMG.JPG` → `IMG.jpg` na dysku bez rozróżniania wielkości liter): zwykłe `rename(2)`
            guard source.lowercased() == destination.lowercased(), let a = FileIdentity.of(path: source), a == FileIdentity.of(path: destination), source != destination,
                  rename(source, destination) == 0 else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination])
            }
            return
        }
        try FileManager.default.moveItem(atPath: source, toPath: destination)
    }

    public func copy(_ source: String, to destination: String) throws {
        guard !exists(destination) else { throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination]) }
        try FileManager.default.copyItem(atPath: source, toPath: destination)
    }

    public func deletePermanently(_ path: String) throws {
        try FileManager.default.removeItem(atPath: path)
    }

    public func trash(_ path: String) throws -> String {
        var result: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
        return (result as URL?)?.path ?? ""
    }

    public func tags(at path: String) -> [String] {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    }

    /// Przez `NSURL`: `URLResourceValues.tagNames` ma setter dopiero od macOS 26, a cel programu to macOS 14.
    ///
    /// **Zapis tagów zeruje kolor etykiety Findera** (etykieta to tag z kolorem; sprawdzone na macOS 26), więc etykietę odczytujemy
    /// przed zapisem i przywracamy po nim: „dodaj tag” nie może po cichu zdejmować kolorów, na których reguły opierają cykl życia plików.
    public func setTags(_ tags: [String], at path: String) throws {
        let label = colorLabel(at: path)
        try (URL(fileURLWithPath: path) as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
        if colorLabel(at: path) != label { try setColorLabel(label, at: path) }
    }

    public func colorLabel(at path: String) -> Int {
        (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.labelNumberKey]).labelNumber) ?? 0
    }

    public func setColorLabel(_ label: Int, at path: String) throws {
        try (URL(fileURLWithPath: path) as NSURL).setResourceValue(label, forKey: .labelNumberKey)
    }

    public func identity(of path: String) -> FileIdentity? { FileIdentity.of(path: path) }

    public func isEmptyDirectory(_ path: String) -> Bool {
        ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? ["x"]).isEmpty
    }

    public func removeEmptyDirectory(_ path: String) throws {
        guard isEmptyDirectory(path) else { return }
        try FileManager.default.removeItem(atPath: path)
    }
}

extension FileOperating {
    /// Domyślnie odmowa: tylko jawnie zaimplementowane operacje mogą kasować na stałe.
    public func deletePermanently(_ path: String) throws { throw CocoaError(.fileWriteNoPermission) }
}
