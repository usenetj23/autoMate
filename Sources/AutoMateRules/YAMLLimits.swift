import Foundation
import Yams

/// Guards YAML from other machines against "billion laughs": a few hundred bytes of nested anchors and aliases expand to billions
/// of nodes when loaded. `compose` keeps aliases as shared values (linear in the text), so the expanded size can be counted with a
/// cap before anything loads the document.
public enum YAMLLimits {
    /// Far above any real configuration (thousands of rules), far below what hurts memory or time.
    public static let maxNodes = 200_000

    /// `false` when the document expands beyond `maxNodes`. Text that does not parse passes: the real parser reports it.
    public static func isWithinLimits(_ text: String, maxNodes: Int = maxNodes) -> Bool {
        guard let node = try? Yams.compose(yaml: text) else { return true }
        var remaining = maxNodes
        return count(node, &remaining)
    }

    private static func count(_ node: Node, _ remaining: inout Int) -> Bool {
        remaining -= 1
        guard remaining >= 0 else { return false }
        switch node {
        case .scalar, .alias:
            return true
        case .mapping(let mapping):
            for (key, value) in mapping where !(count(key, &remaining) && count(value, &remaining)) { return false }
            return true
        case .sequence(let sequence):
            for item in sequence where !count(item, &remaining) { return false }
            return true
        }
    }
}
