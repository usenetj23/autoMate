import AutoMateCore
import Foundation

// The common ground of the optional AI features: what is asked, what can go wrong, which server addresses
// count as "on this computer" and how a JSON answer is found in the model's text. Pure logic; the providers
// and the screens that use it live elsewhere.

public struct AIRequest: Equatable, Sendable {
    public let system: String
    public let user: String
    /// A JSON Schema (as text) for the answer, when the provider can enforce one.
    public let jsonSchema: String?

    public init(system: String, user: String, jsonSchema: String? = nil) {
        self.system = system
        self.user = user
        self.jsonSchema = jsonSchema
    }
}

public enum AIError: Error, Equatable, Sendable {
    case disabled
    case unavailable(String)
    case unauthorized
    case rateLimited
    case timeout
    case cancelled
    case network(String)
    case badResponse(String)
    case invalidEndpoint
    case remoteNeedsHTTPS
    case keyNeedsHTTPS

    /// A short text for the user. It never carries a key or a request body.
    public var message: String {
        switch self {
        case .disabled: return L("Funkcje AI są wyłączone.")
        case .unavailable(let reason): return L("Model jest niedostępny: \(reason)")
        case .unauthorized: return L("Serwer odrzucił dostęp. Sprawdź klucz.")
        case .rateLimited: return L("Serwer ogranicza liczbę zapytań. Spróbuj za chwilę.")
        case .timeout: return L("Model nie odpowiedział w wyznaczonym czasie.")
        case .cancelled: return L("Przerwano.")
        case .network(let detail): return L("Błąd połączenia: \(detail)")
        case .badResponse(let detail): return L("Nieoczekiwana odpowiedź modelu (\(detail)).")
        case .invalidEndpoint: return L("Adres serwera jest niepoprawny.")
        case .remoteNeedsHTTPS: return L("Zdalny serwer musi mieć adres zaczynający się od https://.")
        case .keyNeedsHTTPS:
            return L("Klucz nie zostanie wysłany przez http do nazwy w sieci lokalnej: użyj https://, adresu IP serwera albo usuń klucz.")
        }
    }
}

public protocol AIProvider: Sendable {
    func complete(_ request: AIRequest) async throws -> String
}

public enum AIEndpoint {
    public enum Locality: Equatable, Sendable {
        /// This computer or the local network: nothing leaves it.
        case local
        case remote
    }

    public struct Parsed: Equatable, Sendable {
        public let url: URL
        public let locality: Locality

        /// Czy wolno tu wysłać klucz: https albo adres, którego nie podszyje inne urządzenie w sieci (pętla zwrotna, `localhost`,
        /// prywatny adres IP wpisany wprost). Nazwy `.local` i jednoczłonowe rozwiązuje mDNS/LLMNR, więc przez http — bez klucza.
        public var allowsKey: Bool {
            if url.scheme?.lowercased() == "https" { return true }
            guard let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.host else { return false }
            let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
            if host == "localhost" { return true }
            if host.contains(":") { return AIEndpoint.isLocalIPv6(host) }
            return AIEndpoint.ipv4(host).map(AIEndpoint.isPrivateIPv4) ?? false
        }
    }

    public static func parse(_ text: String) -> Result<Parsed, AIError> {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let rawHost = components.host, !rawHost.isEmpty,
              let url = URL(string: trimmed) else { return .failure(.invalidEndpoint) }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        let locality: Locality = isLocal(host: host) ? .local : .remote
        if locality == .remote, scheme == "http" { return .failure(.remoteNeedsHTTPS) }
        return .success(Parsed(url: url, locality: locality))
    }

    private static func isLocal(host: String) -> Bool {
        if host.contains(":") { return isLocalIPv6(host) }
        // 134744072 and 0x08080808 are other ways to write 8.8.8.8: never treat a bare number as a local name.
        if host.hasPrefix("0x") || host.allSatisfy(\.isNumber) { return false }
        if let octets = ipv4(host) { return isPrivateIPv4(octets) }
        // Goła nazwa bez kropki nie jest lokalna: dopisuje do niej domenę serwer DNS sieci (np. hotelowej), więc trafia do obcego hosta.
        return host == "localhost" || host.hasSuffix(".local")
    }

    static func ipv4(_ host: String) -> [Int]? {
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false)
        // A leading zero makes the resolver read the part as octal (010 is 8), so such a part is not plain decimal.
        guard pieces.count == 4, pieces.allSatisfy({ $0.count == 1 || !$0.hasPrefix("0") }) else { return nil }
        let parts = pieces.map { Int($0) }
        guard parts.allSatisfy({ $0 != nil && (0...255).contains($0!) }) else { return nil }
        return parts.compactMap { $0 }
    }

    static func isPrivateIPv4(_ o: [Int]) -> Bool {
        o[0] == 127 || o[0] == 10 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168)
            || (o[0] == 169 && o[1] == 254)
    }

    static func isLocalIPv6(_ host: String) -> Bool {
        var address = in6_addr()
        guard inet_pton(AF_INET6, host, &address) == 1 else { return false }
        let bytes = withUnsafeBytes(of: &address) { Array($0) }
        let loopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
        let linkLocal = bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80
        let uniqueLocal = (bytes[0] & 0xfe) == 0xfc
        return loopback || linkLocal || uniqueLocal
    }
}

