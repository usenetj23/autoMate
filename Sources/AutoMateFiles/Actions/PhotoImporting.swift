import AutoMateCore
import Foundation
import Photos
import UniformTypeIdentifiers

public enum PhotoImportError: Error, Equatable, LocalizedError, Sendable {
    case accessDenied
    case unsupportedFile(String)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .accessDenied:
            L("Brak zgody na Zdjęcia: nadaj autoMate dostęp w Ustawieniach systemowych (Prywatność i ochrona, Zdjęcia).")
        case .unsupportedFile(let name): L("Plik „\(name)” nie jest zdjęciem ani filmem, więc nie da się go zaimportować do Zdjęć.")
        case .failed(let reason): L("Import do Zdjęć nie powiódł się: \(reason)")
        }
    }
}

/// Granica z biblioteką Zdjęć: w testach atrapa, produkcyjnie PhotoKit.
public protocol PhotoImporting: Sendable {
    func importFile(at path: String, album: String?) throws
}

/// Import przez PhotoKit. Bez albumu wystarcza zgoda „tylko dodawanie”; album (znalezienie albo utworzenie po nazwie) wymaga zgody
/// na odczyt i zapis, bo przy samym dodawaniu nie da się wyszukać istniejących albumów (powstawałyby duplikaty).
/// **Niezweryfikowane na żywo:** wymaga zgody użytkownika w systemie (monit TCC) i `NSPhotoLibrary*UsageDescription` w Info.plist.
public struct SystemPhotoImporter: PhotoImporting {
    public enum MediaKind: Equatable, Sendable { case image, video }

    public init() {}

    public static func mediaKind(forPathExtension ext: String) -> MediaKind? {
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext.lowercased()) else { return nil }
        if type.conforms(to: .image) { return .image }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        return nil
    }

    public func importFile(at path: String, album: String?) throws {
        let url = URL(fileURLWithPath: path)
        guard let kind = Self.mediaKind(forPathExtension: url.pathExtension) else { throw PhotoImportError.unsupportedFile(url.lastPathComponent) }
        try authorize(level: album == nil ? .addOnly : .readWrite)
        do {
            try PHPhotoLibrary.shared().performChangesAndWait {
                let creation = kind == .image
                    ? PHAssetChangeRequest.creationRequestForAssetFromImage(atFileURL: url)
                    : PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                guard let placeholder = creation?.placeholderForCreatedAsset else { return }
                if let album { Self.add(placeholder, toAlbumNamed: album) }
            }
        } catch {
            throw PhotoImportError.failed(error.localizedDescription)
        }
    }

    private static func add(_ placeholder: PHObjectPlaceholder, toAlbumNamed title: String) {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", title)
        let existing = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options)
        if let collection = existing.firstObject {
            PHAssetCollectionChangeRequest(for: collection)?.addAssets([placeholder] as NSArray)
        } else {
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title).addAssets([placeholder] as NSArray)
        }
    }

    /// Zgoda bywa nieustalona (pierwszy raz): prosimy i czekamy na odpowiedź użytkownika.
    private func authorize(level: PHAccessLevel) throws {
        var status = PHPhotoLibrary.authorizationStatus(for: level)
        if status == .notDetermined {
            let answered = DispatchSemaphore(value: 0)
            PHPhotoLibrary.requestAuthorization(for: level) { granted in
                status = granted
                answered.signal()
            }
            // pod launchd monit może się nie pokazać: bez limitu wątek wykonawcy wisiałby na zawsze
            if answered.wait(timeout: .now() + 120) == .timedOut { throw PhotoImportError.accessDenied }
        }
        guard status == .authorized || status == .limited else { throw PhotoImportError.accessDenied }
    }
}
