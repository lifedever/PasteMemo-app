import SwiftUI
import Translation

/// Invisible view whose only job is to own the `.translationTask` session for
/// `AppleTranslationCoordinator` — macOS 15 offers no other way to obtain a
/// `TranslationSession`. Mounted in the quick panel's and main window's
/// backgrounds; the drain loop lives here because the non-Sendable session
/// must not leave the closure's isolation region, so only Sendable work items
/// cross into the coordinator. Multiple mounted hosts are safe: they observe
/// the same configuration and pull from the same queue, and each request is
/// dequeued exactly once.
@available(macOS 15.0, *)
struct TranslationHostView: View {
    @ObservedObject private var coordinator = AppleTranslationCoordinator.shared

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            // @Sendable keeps this closure nonisolated: formed inside a
            // MainActor View body it would otherwise inherit MainActor
            // isolation, merging the non-Sendable session into the MainActor
            // region — after which Swift 6 forbids handing it to the session's
            // own nonisolated async methods.
            .translationTask(coordinator.configuration) { @Sendable session in
                // One closure run drains everything queued for its language
                // pair, then returns (the session dies with the closure; the
                // next request fires a new one via invalidate/new config).
                // Re-runs with an empty queue are no-ops, which absorbs the
                // double trigger of "replace configuration + invalidate".
                do {
                    // No-op when the language models are already installed;
                    // otherwise presents the system download prompt on this
                    // view's window.
                    try await session.prepareTranslation()
                } catch {
                    await coordinator.failAllQueued(target: session.targetLanguage, with: error)
                    return
                }
                while let work = await coordinator.takeNext(matching: session.targetLanguage) {
                    do {
                        let response = try await session.translate(work.text)
                        await coordinator.complete(work.id, with: .success(response.targetText))
                    } catch is CancellationError {
                        // Configuration changed under us and SwiftUI cancelled
                        // this closure; the request is still wanted — hand it
                        // back for the replacement session.
                        await coordinator.requeue(work.id)
                        return
                    } catch {
                        await coordinator.complete(work.id, with: .failure(error))
                    }
                }
            }
    }
}
