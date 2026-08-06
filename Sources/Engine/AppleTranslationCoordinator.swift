import Foundation
import Translation

/// On-device translation via the Apple Translation framework.
///
/// On macOS 15 a `TranslationSession` can only be obtained through the SwiftUI
/// `.translationTask` modifier (the imperative initializer is macOS 26+), so
/// this coordinator bridges imperative `translate(...)` calls into the session
/// closure: callers enqueue a request with a continuation, the coordinator
/// publishes a `configuration` that a hidden host view feeds to
/// `.translationTask`, and the closure drains the queue. Re-running the closure
/// for new content on the same language pair uses `Configuration.invalidate()`
/// as documented.
@available(macOS 15.0, *)
@MainActor
final class AppleTranslationCoordinator: ObservableObject {
    static let shared = AppleTranslationCoordinator()

    enum TranslationState {
        case translating
        case ready(String)
        case failed(String)
    }

    /// Session-lifetime cache and UI state in one: absence = idle, `.ready`
    /// entries double as the translation cache (never persisted to SwiftData —
    /// translations are cheap to recompute and depend on the target-language
    /// setting).
    @Published private(set) var states: [TranslationKey: TranslationState] = [:]

    /// Observed by `TranslationHostView`; mutating it (or replacing it) makes
    /// SwiftUI re-run the translation closure.
    @Published private(set) var configuration: TranslationSession.Configuration?

    private struct PendingRequest {
        let id: UUID
        let key: TranslationKey
        let text: String
        let target: Locale.Language
        let continuation: CheckedContinuation<String, Error>
    }

    /// What the session closure sees of a request; the continuation stays
    /// behind in `inFlight` so it can only be resumed through
    /// `complete`/`requeue` (exactly-once by construction).
    struct SessionWorkItem: Sendable {
        let id: UUID
        let key: TranslationKey
        let text: String
        let target: Locale.Language
    }

    /// FIFO of requests not yet picked up by a session closure.
    private var queue: [PendingRequest] = []
    private var inFlight: [UUID: PendingRequest] = [:]

    private init() {}

    func state(for key: TranslationKey) -> TranslationState? {
        states[key]
    }

    func cachedTranslation(for key: TranslationKey) -> String? {
        if case .ready(let text) = states[key] { return text }
        return nil
    }

    @discardableResult
    func translate(text: String, itemID: String, target: Locale.Language) async throws -> String {
        let key = TranslationKey(itemID: itemID, targetLanguage: target.minimalIdentifier)
        if let cached = cachedTranslation(for: key) { return cached }
        states[key] = .translating
        return try await withCheckedThrowingContinuation { continuation in
            queue.append(PendingRequest(
                id: UUID(), key: key, text: text, target: target, continuation: continuation
            ))
            fireSession(target: target)
        }
    }

    /// Cancel requests still waiting in the queue (panel dismissed). A request
    /// already being translated is left to finish on its own — its result just
    /// lands in the cache (or `.failed`) for the next time the panel opens.
    func cancelPending() {
        guard !queue.isEmpty else { return }
        for request in queue {
            states[request.key] = nil
            request.continuation.resume(throwing: CancellationError())
        }
        queue.removeAll()
    }

    private func fireSession(target: Locale.Language) {
        if configuration?.target == target {
            // Same language pair, new content: the documented way to make
            // `.translationTask` re-run its closure.
            configuration?.invalidate()
        } else {
            configuration = TranslationSession.Configuration(source: nil, target: target)
        }
    }

    // The drain loop itself lives in `TranslationHostView`'s `.translationTask`
    // closure — the non-Sendable session must never leave that closure's
    // isolation region — so the closure talks to this coordinator exclusively
    // through the Sendable work-item API below.

    /// Only hand out requests matching this session's language pair: a stale
    /// closure (cancelled but still running) must not steal requests aimed at
    /// the replacement session.
    func takeNext(matching target: Locale.Language?) -> SessionWorkItem? {
        guard let index = queue.firstIndex(where: { target == nil || $0.target == target }) else {
            return nil
        }
        let request = queue.remove(at: index)
        inFlight[request.id] = request
        return SessionWorkItem(id: request.id, key: request.key, text: request.text, target: request.target)
    }

    func complete(_ id: UUID, with result: Result<String, any Error>) {
        guard let request = inFlight.removeValue(forKey: id) else { return }
        switch result {
        case .success(let text):
            states[request.key] = .ready(text)
            request.continuation.resume(returning: text)
        case .failure(let error):
            states[request.key] = .failed(error.localizedDescription)
            request.continuation.resume(throwing: error)
        }
    }

    /// Hand a dequeued request back after the session closure was cancelled
    /// (configuration change): the request is still wanted by the replacement
    /// session.
    func requeue(_ id: UUID) {
        guard let request = inFlight.removeValue(forKey: id) else { return }
        queue.insert(request, at: 0)
    }

    func failAllQueued(target: Locale.Language?, with error: any Error) {
        while let work = takeNext(matching: target) {
            complete(work.id, with: .failure(error))
        }
    }

    /// Availability of the "en → target" pair as a representative probe for
    /// whether the target language's model is installed (Apple downloads
    /// models per language, not per pair). Shared by the settings hint and
    /// the quick panel's pin-during-download logic. LanguageAvailability is
    /// not Sendable, so it lives entirely in this nonisolated region.
    nonisolated static func availabilityStatus(targetIdentifier: String) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(
            from: Locale.Language(identifier: "en"),
            to: Locale.Language(identifier: targetIdentifier)
        )
    }
}

/// Protocol shim so phase-2 backends (OpenAI-compatible APIs) can swap in
/// without touching UI call sites.
@available(macOS 15.0, *)
struct AppleTranslationProvider: TranslationProvider {
    let providerID = "apple.translation"
    let requiresNetworkAccess = false

    func supportedTargetLanguages() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }

    func translate(_ text: String, to target: Locale.Language) async throws -> String {
        try await AppleTranslationCoordinator.shared.translate(
            text: text,
            itemID: "raw-\(text.hashValue)",
            target: target
        )
    }
}
