import AppKit
import Combine
import Observation
import SwiftUI

/// Upgrade-only appearance chooser. Preview changes are local until confirmation.
@MainActor @Observable
final class AppearanceIntro {
    static let shared = AppearanceIntro(defaults: .standard)
    private static let version = 1
    private static let versionKey = "appearanceIntroVersion"
    private static let windowID = "appearanceIntro"

    private let defaults: UserDefaults
    private var pending = false
    private var ready = false
    private var waitForWindow = false
    private var panelEvents: AnyCancellable?
    var selection = SettingsAccent.orange

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// Called before any migrations or creation of the SwiftData store. Only the app's
    /// persistent domain is relevant, not registered defaults or global preferences.
    func prepare(preferenceKeys: Set<String>, hasStore: Bool) {
        guard defaults.integer(forKey: Self.versionKey) < Self.version else { return }
        // AppKit also uses the NS prefix for the user's saved PasteMemo windows.
        let frames: Set<String> = ["SettingsWindow", "SettingsWindowV2", "SettingsUserResize",
                                   "MainManagerWindow", "AutomationManagerWindow"]
        let systemPrefixes = ["NS", "Apple", "com.apple.", "WebKit", "SwiftUI"]
        let hasPreferences = preferenceKeys.contains { key in
            if key.hasPrefix("NSWindow Frame ") { return frames.contains(String(key.dropFirst("NSWindow Frame ".count))) }
            return key != Self.versionKey && !systemPrefixes.contains(where: key.hasPrefix)
        }
        if (hasStore || hasPreferences) && defaults.object(forKey: "settingsAccent") == nil {
            pending = true
        } else {
            markSeen()
        }
    }

    private func markSeen() {
        pending = false
        panelEvents = nil
        defaults.set(Self.version, forKey: Self.versionKey)
    }

    func observePanel() {
        guard pending else { return }
        panelEvents = NotificationCenter.default.publisher(for: .quickPanelDidShow)
            .sink { [weak self] _ in self?.panelWasShown() }
    }

    func panelWasShown() {
        // A fast paste can finish before the launch timer fires. Do not reactivate
        // PasteMemo over its paste target even when the panel is already gone.
        waitForWindow = true
    }

    func takePresentation(panelVisible: Bool, openingWindow: Bool = false) -> Bool {
        guard pending else { return false }
        guard defaults.object(forKey: "settingsAccent") == nil else {
            markSeen()
            return false
        }
        if panelVisible { panelWasShown(); return false }
        guard !waitForWindow || openingWindow else { return false }
        // Count showing the window, including a dismissal via the red close button.
        markSeen()
        return true
    }

    func finish(confirm: Bool) {
        if confirm { defaults.set(selection.rawValue, forKey: "settingsAccent") }
    }

    /// Called once any earlier onboarding / shelf introduction has closed.
    func schedule() {
        guard pending else { return }
        ready = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.presentIfNeeded(openingWindow: false)
        }
    }

    func windowOpened() {
        guard ready && pending else { return }
        presentIfNeeded(openingWindow: true)
    }

    private func presentIfNeeded(openingWindow: Bool) {
        guard pending, takePresentation(panelVisible: QuickPanelWindowController.shared.isVisible,
                                        openingWindow: openingWindow) else { return }
        WindowManager.shared.show(
            id: Self.windowID, title: L10n.tr("appearanceIntro.title"),
            size: NSSize(width: AppearanceIntroView.width, height: 490),
            floating: false, styleMask: [.titled, .closable, .fullSizeContentView],
            autoResizesToContent: true,
            content: {
                AppearanceIntroView(intro: self) { confirmed in
                    self.finish(confirm: confirmed)
                    WindowManager.shared.close(id: Self.windowID)
                }.localized()
            },
            beforeShow: { window in
                window.titleVisibility = .hidden
                window.titlebarAppearsTransparent = true
                window.isMovableByWindowBackground = true
            }
        )
    }
}
