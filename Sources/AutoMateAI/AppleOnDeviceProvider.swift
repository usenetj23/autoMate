import AutoMateCore
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Model Apple Foundation Models **na urządzeniu** (macOS 26, Apple Intelligence): bez serwera, bez klucza, nic nie opuszcza Maca.
public struct AppleOnDeviceProvider: AIProvider {
    public init() {}

    /// `nil`, gdy model jest gotowy; inaczej powód po polsku.
    public static func unavailableReason() -> String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible: return L("Ten Mac nie obsługuje Apple Intelligence.")
                case .appleIntelligenceNotEnabled: return L("Włącz Apple Intelligence w Ustawieniach systemowych.")
                case .modelNotReady: return L("Model Apple Intelligence jeszcze się pobiera albo nie jest gotowy.")
                @unknown default: return L("Model na urządzeniu jest niedostępny.")
                }
            }
        }
        #endif
        return L("Model na urządzeniu wymaga macOS 26 i Apple Intelligence.")
    }

    public func complete(_ request: AIRequest) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            if let reason = Self.unavailableReason() { throw AIError.unavailable(reason) }
            do {
                let session = LanguageModelSession(instructions: request.system)
                return try await session.respond(to: request.user).content
            } catch is CancellationError {
                throw AIError.cancelled
            } catch {
                throw AIError.network(error.localizedDescription)
            }
        }
        #endif
        throw AIError.unavailable(Self.unavailableReason() ?? L("Model niedostępny."))
    }
}
