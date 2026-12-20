import AutoMateCore
import Foundation
import Observation

public enum AIKeys {
    public static let enabled = "aiEnabled"
    public static let endpoint = "aiEndpoint"
    public static let model = "aiModel"
    public static let noticeShown = "aiNoticeShown"
    public static let keychainAccount = "openai"
    public static let provider = "aiProvider"
}

public enum AIProviderKind: String, CaseIterable, Sendable {
    /// Model Apple na urządzeniu (domyślny, gdy dostępny): bez serwera i klucza.
    case apple
    case openai
}

/// Jedyne drzwi do funkcji AI: wybiera dostawcę z ustawień, pilnuje jednego zapytania naraz, limitu czasu i anulowania. **Domyślnie
/// wyłączone**: bez przełącznika nic nie jest budowane ani wysyłane, a każde zapytanie wynika z kliknięcia przycisku funkcji.
@MainActor @Observable
public final class AIService {
    public static let shared = AIService()
    public static let requestTimeout: TimeInterval = 60

    public private(set) var isBusy = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keyReader: @Sendable () -> String?
    @ObservationIgnored private lazy var runner = AIRunner(
        timeout: Self.requestTimeout,
        isEnabled: { [unowned self] in isEnabled },
        availability: { [unowned self] in availability() },
        makeProvider: { [unowned self] in try makeProvider() },
        onBusyChange: { [unowned self] in isBusy = $0 })

    public init(defaults: UserDefaults = .standard, keyReader: @escaping @Sendable () -> String? = { KeychainStore.read(account: AIKeys.keychainAccount) }) {
        self.defaults = defaults
        self.keyReader = keyReader
    }

    public var isEnabled: Bool { defaults.bool(forKey: AIKeys.enabled) }
    private var endpointText: String { defaults.string(forKey: AIKeys.endpoint) ?? "" }
    private var modelName: String { (defaults.string(forKey: AIKeys.model) ?? "").trimmingCharacters(in: .whitespaces) }

    /// Wybrany dostawca; bez wyboru: model na urządzeniu, gdy jest gotowy, inaczej serwer zgodny z API OpenAI.
    public var kind: AIProviderKind {
        if let raw = defaults.string(forKey: AIKeys.provider), let kind = AIProviderKind(rawValue: raw) { return kind }
        return AppleOnDeviceProvider.unavailableReason() == nil ? .apple : .openai
    }

    public func availability() -> AIAvailability {
        guard isEnabled else { return .disabled }
        if kind == .apple { return AppleOnDeviceProvider.unavailableReason().map(AIAvailability.unavailable) ?? .ready }
        if case .failure(let error) = AIEndpoint.parse(endpointText) { return .unavailable(error.message) }
        return modelName.isEmpty ? .unavailable(L("Podaj nazwę modelu.")) : .ready
    }

    private func makeProvider() throws -> AIProvider {
        if kind == .apple { return AppleOnDeviceProvider() }
        return OpenAICompatibleProvider(endpoint: try AIEndpoint.parse(endpointText).get(), model: modelName, apiKey: keyReader(), timeout: Self.requestTimeout)
    }

    /// Modele oferowane przez serwer; tylko po kliknięciu.
    public func listModels() async throws -> [String] {
        guard isEnabled else { throw AIError.disabled }
        return try await OpenAICompatibleProvider.listModels(endpoint: try AIEndpoint.parse(endpointText).get(), apiKey: keyReader())
    }

    public func run(_ request: AIRequest) async throws -> String { try await runner.run(request) }
    public func cancel() { runner.cancel() }
}
