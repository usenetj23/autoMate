import Foundation

/// Costly results derived from a file's content (extracted text, fields read by the model), kept in memory across rule engine
/// rebuilds. The key is the file version (identity, size, modification date), so an edited file is read again. Bounded by total
/// text size; the oldest entries go first.
public final class InsightCache: @unchecked Sendable {
    public struct Key: Hashable, Sendable {
        let path: String
        let size: Int64
        let modified: Date

        init?(_ snapshot: FileSnapshot) {
            guard let size = snapshot.size, let modified = snapshot.dateModified else { return nil }
            path = snapshot.path
            self.size = size
            self.modified = modified
        }
    }

    private struct FieldKey: Hashable { let file: Key; let description: String }

    static let maxTextBytes = 32 * 1_048_576
    /// Pliki bez tekstu (zdjęcia bez napisów, archiwa) nie zajmują bajtów, więc osobny limit liczby wpisów.
    static let maxTexts = 20_000
    static let maxFields = 20_000

    private let lock = NSLock()
    private var texts: [Key: String?] = [:]
    /// Kolejka FIFO z przesuwanym początkiem (`removeFirst` na tablicy był O(n) przy każdym usunięciu).
    private var order: [Key] = []
    private var head = 0
    private var textBytes = 0
    private var fields: [FieldKey: FieldExtraction] = [:]

    func text(_ key: Key) -> String?? { lock.withLock { texts[key] } }

    func setText(_ text: String?, _ key: Key) {
        lock.withLock {
            guard texts[key] == nil else { return }
            texts[key] = .some(text)
            order.append(key)
            textBytes += text?.utf8.count ?? 0
            while textBytes > Self.maxTextBytes || texts.count > Self.maxTexts, head < order.count {
                let oldest = order[head]
                head += 1
                textBytes -= (texts.removeValue(forKey: oldest) ?? nil)?.utf8.count ?? 0
            }
            if head > 4_096, head * 2 > order.count {                     // od czasu do czasu zwalnia zużyty początek kolejki
                order.removeFirst(head)
                head = 0
            }
        }
    }

    func field(_ description: String, _ key: Key) -> FieldExtraction? {
        lock.withLock { fields[FieldKey(file: key, description: description)] }
    }

    func setField(_ outcome: FieldExtraction, _ description: String, _ key: Key) {
        lock.withLock {
            if fields.count >= Self.maxFields { fields.removeAll() }
            fields[FieldKey(file: key, description: description)] = outcome
        }
    }
}
