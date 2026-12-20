/// Tekst wejścia skrótu i rozwijanie szablonów powiadomień.
public enum TriggerInput {
    /// Słowo zdarzenia, a przy `includeDetail` i niepustym detalu — w drugiej linii detal.
    public static func text(event: TriggerEvent, detail: String?, includeDetail: Bool) -> String {
        guard includeDetail, let detail, !detail.isEmpty else { return event.rawValue }
        return "\(event.rawValue)\n\(detail)"
    }

    /// Rozwija tokeny `{event}`, `{detail}` i `{item}` (element zdarzenia, np. nadawca; brak = pusty tekst) oraz `{trigger}` w jednym przejściu,
    /// więc token zawarty w podstawionej wartości (np. tytule okna) nie jest rozwijany ponownie.
    public static func render(_ template: String, event: TriggerEvent, detail: String?, trigger: String, item: String? = nil) -> String {
        let values = ["event": event.rawValue, "detail": detail ?? "", "trigger": trigger, "item": item ?? ""]
        var result = ""
        var rest = template[...]
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            let afterOpen = rest.index(after: open)
            if let close = rest[afterOpen...].firstIndex(of: "}"),
               let value = values[String(rest[afterOpen..<close])] {
                result += value
                rest = rest[rest.index(after: close)...]
            } else {
                result += "{"
                rest = rest[afterOpen...]
            }
        }
        return result + rest
    }
}
