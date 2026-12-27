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
    private enum Phase { case inactive, queued, waitingForWindow }
    private var phase = Phase.inactive
    private var earlierIntroductionsFinished = false
    private var interruptions: AnyCancellable?
    var selection = SettingsAccent.orange { didSet { pickedAccent = true } }
    var presentation = QuickPanelPresentation.window { didSet { pickedLayout = true } }
    @ObservationIgnored private var pickedAccent = false
    @ObservationIgnored private var pickedLayout = false
    private(set) var shelfAtTop = false

    /// 旧版贴边条介绍和新版布局选择只展示其一，缺权限时先不消耗任一标记。
    var includesShelfIntro: Bool {
        phase != .inactive && defaults.object(forKey: "settingsAccent") == nil
    }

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
        // Only a fresh install can be retired before the launch permission check.
        // Even an existing color must not consume the version during a permission handoff.
        if hasStore || hasPreferences {
            phase = .queued
        } else {
            markSeen()
        }
    }

    private func markSeen() {
        phase = .inactive
        interruptions = nil
        defaults.set(Self.version, forKey: Self.versionKey)
    }

    func observeInterruptions() {
        guard phase != .inactive else { return }
        let center = NotificationCenter.default
        interruptions = center.publisher(for: .quickPanelDidShow)
            .merge(with: center.publisher(for: .relayPanelDidShow),
                   center.publisher(for: .accessibilitySettingsWillOpen))
            .sink { [weak self] _ in self?.deferUntilWindow() }
    }

    private func deferUntilWindow() {
        // A paste, relay or permission handoff may finish before the launch timer.
        // Never bring PasteMemo back just because the interruption is over.
        if phase == .queued { phase = .waitingForWindow }
    }

    struct Context {
        var needsAccessibility = false
        var settingsVisible = false
        var mainVisible = false
        var quickPanelVisible = false
        var relayVisible = false

        @MainActor static var current: Self {
            Self(needsAccessibility: !AXIsProcessTrusted(),
                 settingsVisible: WindowManager.shared.window(for: "settings")?.isVisible == true,
                 mainVisible: WindowManager.shared.window(for: "main")?.isVisible == true,
                 quickPanelVisible: QuickPanelWindowController.shared.isVisible,
                 relayVisible: RelayManager.shared.isPanelVisible)
        }
    }

    func takePresentation(_ context: Context = .init(), openingWindow: Bool = false) -> Bool {
        guard phase != .inactive else { return false }
        if context.needsAccessibility || context.quickPanelVisible || context.relayVisible {
            deferUntilWindow()
            return false
        }
        guard defaults.object(forKey: "settingsAccent") == nil else {
            markSeen()
            return false
        }
        if phase == .waitingForWindow {
            guard openingWindow else { return false }
        } else if openingWindow || context.settingsVisible || context.mainVisible {
            // The first window opened during the countdown belongs to the user.
            deferUntilWindow()
            return false
        }
        // Count showing the window, including a dismissal via the red close button.
        loadPreview()
        markGuideSeen()
        return true
    }

    private func markGuideSeen() {
        markSeen()
        defaults.set(true, forKey: ShelfIntro.seenKey)
    }

    // Read on presentation, not during launch. Layout can change while the guide is queued.
    func loadPreview() {
        selection = defaults.string(forKey: "settingsAccent").flatMap(SettingsAccent.init(rawValue:)) ?? .orange
        presentation = defaults.string(forKey: QuickPanelSettings.presentationKey)
            .flatMap(QuickPanelPresentation.init(rawValue:)) ?? .window
        shelfAtTop = defaults.string(forKey: QuickPanelSettings.shelfEdgeKey) == QuickPanelShelfEdge.top.rawValue
        pickedAccent = false
        pickedLayout = false
    }

    func finish(confirm: Bool) {
        guard confirm else { return }
        // The window is non-modal. Don't undo a change made in Settings or the live
        // panel while the user was choosing only the other option here.
        if pickedAccent || defaults.object(forKey: "settingsAccent") == nil {
            defaults.set(selection.rawValue, forKey: "settingsAccent")
        }
        if pickedLayout || defaults.object(forKey: QuickPanelSettings.presentationKey) == nil {
            defaults.set(presentation.rawValue, forKey: QuickPanelSettings.presentationKey)
        }
    }

    /// Called once any earlier onboarding / shelf introduction has closed.
    func schedule(needsAccessibility: Bool) {
        guard phase != .inactive else { return }
        earlierIntroductionsFinished = true
        if needsAccessibility { deferUntilWindow() }
        guard phase == .queued else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.phase == .queued else { return }
            self.presentIfNeeded(openingWindow: false)
        }
    }

    func windowOpened() {
        guard earlierIntroductionsFinished else {
            deferUntilWindow()
            return
        }
        presentIfNeeded(openingWindow: true)
    }

    private func presentIfNeeded(openingWindow: Bool) {
        guard phase != .inactive, takePresentation(.current, openingWindow: openingWindow) else { return }
        show()
    }

    /// Explicit replay is available even after the one-time introduction has been dismissed.
    func showFromSettings() {
        if WindowManager.shared.window(for: Self.windowID)?.isVisible != true {
            loadPreview()
            if phase != .inactive && !Context.current.needsAccessibility { markGuideSeen() }
        }
        show()
    }

    private func show() {
        WindowManager.shared.show(
            id: Self.windowID, title: L10n.tr("appearanceIntro.title"),
            size: NSSize(width: AppearanceIntroView.width, height: 525),
            floating: false, styleMask: [.titled, .closable, .fullSizeContentView],
            autoResizesToContent: true,
            content: {
                AppearanceIntroView(intro: self) { confirmed in
                    self.finish(confirm: confirmed)
                    WindowManager.shared.close(id: Self.windowID)
                }.localized()
            },
            beforeShow: Self.configureWindow
        )
    }

    static func configureWindow(_ window: NSWindow) {
        // Only the illustration extends beneath the transparent title bar.
        (window.contentViewController as? NSHostingController<AnyView>)?.safeAreaRegions = []
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
    }
}
