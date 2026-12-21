import AutoMateCore
import Foundation

/// Code a rule points to on disk (script file, Automator workflow) runs as this user with all of the app's permissions, so it gets
/// the same check as the configuration files: it must belong to this user and nobody else may change it or its folder (otherwise
/// another account, or anyone writing to a shared folder, could swap its content).
enum ExternalCodeSafety {
    /// Sprawdza ścieżkę podaną w regule, plik docelowy dowiązania i folder każdego z nich, a dla pliku z `#!` także interpreter
    /// (dowiązanie z bezpiecznego folderu do pliku w folderze zapisywalnym przez innych nie może tego ominąć).
    static func problem(atPath path: String) -> String? {
        var items = [(path, L("plik")), ((path as NSString).deletingLastPathComponent, L("jego folder"))]
        if let real = realPath(path), real != path {
            items += [(real, L("plik")), ((real as NSString).deletingLastPathComponent, L("jego folder"))]
        }
        if let interpreter = interpreter(of: path) {
            items += [(interpreter, L("interpreter")), ((interpreter as NSString).deletingLastPathComponent, L("folder interpretera"))]
        }
        return firstProblem(in: items)
    }

    private static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }

    /// Pierwsze słowo po `#!` (np. `/usr/bin/python3`, `/usr/bin/env`); `nil`, gdy plik go nie ma.
    static func interpreter(of path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 512), head.starts(with: Data("#!".utf8)),
              let line = String(data: head.dropFirst(2), encoding: .utf8)?.split(separator: "\n").first,
              let word = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).first, word.hasPrefix("/") else { return nil }
        return realPath(String(word)) ?? String(word)
    }

    private static func firstProblem(in items: [(String, String)]) -> String? {
        for (item, what) in items {
            var info = stat()
            guard stat(item, &info) == 0 else { continue }
            if info.st_uid != getuid(), info.st_uid != 0 {
                return L("\(what) „\(item)” nie należy do bieżącego użytkownika")
            }
            // Folder z bitem „sticky” (jak /tmp) chroni cudze pliki, ale tu i tak żądamy braku zapisu przez innych.
            if info.st_mode & (S_IWGRP | S_IWOTH) != 0 {
                return L("\(what) „\(item)” jest zapisywalny przez grupę lub innych (chmod go-w)")
            }
        }
        return nil
    }

    /// Plik z własnym interpreterem (`#!`) i prawem wykonania uruchamiamy bezpośrednio: skrypt Pythona z Hazela nie może trafić do zsh.
    static func runsItself(_ path: String) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: path), let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 2)) == Data("#!".utf8)
    }
}
