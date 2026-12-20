import Foundation

/// Obserwuje plik, który może nie istnieć, bez pollingu: katalog nadrzędny zgłasza utworzenie, usunięcie
/// i podmianę pliku (rename), a sam plik, gdy istnieje, także zapis w miejscu i zmianę uprawnień, których
/// katalog nie zgłasza. Po każdej serii zdarzeń (debounce) oba deskryptory są otwierane na nowo,
/// a dopiero potem wołane jest `onChange`, więc żadna zmiana nie wypada między odczytem a uzbrojeniem.
///
/// Zdarzenia dotyczą całego katalogu (także innych plików), więc odbiorca ma ignorować niezmienioną treść.
/// Stan zmienny tylko na `queue`.
public final class SiblingFileWatcher: @unchecked Sendable {
    private static let debounce: DispatchTimeInterval = .milliseconds(500)

    private let path: String
    private let directory: String
    private let onChange: @Sendable () -> Void
    private let queue = DispatchQueue(label: "pl.automate.sibling-file-watcher")
    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    public init(path: String, onChange: @escaping @Sendable () -> Void) {
        self.path = path
        self.directory = (path as NSString).deletingLastPathComponent
        self.onChange = onChange
        rearm()
    }

    deinit {
        directorySource?.cancel()
        fileSource?.cancel()
    }

    /// Otwiera deskryptory na nowo. Katalog usunięty lub przeniesiony nie zgłosi już niczego,
    /// a ponawianie byłoby pollingiem, więc po jego odtworzeniu woła to SIGHUP.
    public func rearm() {
        queue.sync { arm() }
    }

    private func arm() {
        directorySource = replace(directorySource, path: directory, mask: [.write, .rename, .delete])
        fileSource = replace(fileSource, path: path, mask: [.write, .extend, .rename, .delete, .attrib])
    }

    /// Najpierw nowy, potem zamknięcie starego: nie ma chwili bez obserwacji.
    private func replace(
        _ old: DispatchSourceFileSystemObject?, path: String, mask: DispatchSource.FileSystemEvent
    ) -> DispatchSourceFileSystemObject? {
        defer { old?.cancel() }
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: mask, queue: queue)
        source.setEventHandler { [weak self] in self?.schedule() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    private func schedule() {
        pending?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            arm()
            onChange()
        }
        pending = item
        queue.asyncAfter(deadline: .now() + Self.debounce, execute: item)
    }
}
