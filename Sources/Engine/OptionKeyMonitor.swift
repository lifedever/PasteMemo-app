import AppKit

@MainActor
@Observable
final class OptionKeyMonitor {
    static let shared = OptionKeyMonitor()
    var isOptionPressed = false
    private init() {
        // The panel normally orders out without dismantling its SwiftUI hierarchy.
        for name: Notification.Name in [.quickPanelWillDismiss, .quickPanelPinnedResignKey,
                                        NSApplication.didResignActiveNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(reset), name: name, object: nil)
        }
    }

    @objc private func reset() { isOptionPressed = false }
}
