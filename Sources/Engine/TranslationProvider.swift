import Foundation

/// Abstraction over a translation backend. Phase 1 ships only the on-device
/// Apple Translation backend (macOS 15+); an OpenAI-compatible remote backend
/// is planned as phase 2 and will plug in behind this same protocol.
protocol TranslationProvider {
    var providerID: String { get }

    /// True when the provider sends text off-device. Used to block translation
    /// of sensitive clips for remote backends (on-device backends are exempt).
    var requiresNetworkAccess: Bool { get }

    func supportedTargetLanguages() async -> [Locale.Language]

    func translate(_ text: String, to target: Locale.Language) async throws -> String
}
