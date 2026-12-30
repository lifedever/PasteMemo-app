import AppKit
import SwiftUI
import Testing
@testable import PasteMemo

@MainActor
struct AppearanceIntroTests {
    private func isolated(_ run: (UserDefaults) throws -> Void) throws {
        let id = "AppearanceIntroTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        try run(defaults)
    }

    @Test func existingPreferencesOrStore() throws {
        for key in ["hasCompletedOnboarding", "retentionDays", "appearanceMode", "mcpEnabled.migrationApplied",
                    "NSWindow Frame SettingsWindowV2", "NSWindow Frame MainManagerWindow", nil] {
            try isolated { defaults in
                let intro = AppearanceIntro(defaults: defaults)
                intro.prepare(preferenceKeys: key.map { [$0] } ?? [], hasStore: key == nil)
                #expect(intro.takePresentation())
                #expect(intro.selection == .orange)
            }
        }
    }

    @Test func freshInstallStaysSilentAfterOnboarding() throws {
        try isolated { defaults in
            let first = AppearanceIntro(defaults: defaults)
            first.prepare(preferenceKeys: ["NSLanguages", "AppleLanguages"], hasStore: false)
            #expect(!first.takePresentation())
            #expect(defaults.integer(forKey: "appearanceIntroVersion") == 1)
            let next = AppearanceIntro(defaults: defaults)
            next.prepare(preferenceKeys: ["hasCompletedOnboarding"], hasStore: true)
            #expect(!next.takePresentation(openingWindow: true))
            #expect(defaults.object(forKey: "settingsAccent") == nil)
        }
    }

    @Test func explicitChoiceIncludingOrangeIsRespected() throws {
        for choice in SettingsAccent.allCases {
            try isolated { defaults in
                defaults.set(choice.rawValue, forKey: "settingsAccent")
                let intro = AppearanceIntro(defaults: defaults)
                intro.prepare(preferenceKeys: ["settingsAccent"], hasStore: true)
                #expect(!intro.takePresentation())
                #expect(defaults.integer(forKey: "appearanceIntroVersion") == 1)
                #expect(defaults.string(forKey: "settingsAccent") == choice.rawValue)
            }
        }
    }

    @Test func shownOnceEvenWhenClosedWithoutConfirming() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(intro.takePresentation())
            #expect(defaults.integer(forKey: "appearanceIntroVersion") == 1)
            #expect(!intro.takePresentation(openingWindow: true))
            let reopened = AppearanceIntro(defaults: defaults)
            reopened.prepare(preferenceKeys: [], hasStore: true)
            #expect(!reopened.takePresentation())
            #expect(defaults.object(forKey: "settingsAccent") == nil)
        }
    }

    @Test func laterDiscardsPreviewAndKeepsDefault() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(intro.takePresentation())
            intro.selection = .blue
            #expect(defaults.object(forKey: "settingsAccent") == nil)
            intro.finish(confirm: false)
            let choice = AppStorage(wrappedValue: SettingsAccent.orange, "settingsAccent", store: defaults)
            #expect(choice.wrappedValue == .orange)
            #expect(!intro.takePresentation())
        }
    }

    @Test func confirmPersistsOnlyTheSelectedColor() throws {
        for color in SettingsAccent.allCases {
            try isolated { defaults in
                let intro = AppearanceIntro(defaults: defaults)
                intro.prepare(preferenceKeys: [], hasStore: true)
                #expect(intro.takePresentation())
                intro.selection = color
                intro.finish(confirm: true)
                #expect(defaults.string(forKey: "settingsAccent") == color.rawValue)
            }
        }
    }

    @Test func missingPermissionDoesNotPresentOrConsumeVersion() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: ["hasCompletedOnboarding"], hasStore: true)
            #expect(!intro.takePresentation(.init(needsAccessibility: true)))
            #expect(!intro.takePresentation(.init(needsAccessibility: true), openingWindow: true))
            #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
        }
    }

    @Test func lostPermissionDoesNotMarkAnExistingColorAsSeen() throws {
        try isolated { defaults in
            defaults.set("blue", forKey: "settingsAccent")
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: ["settingsAccent"], hasStore: true)
            intro.schedule(needsAccessibility: true)
            #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
            #expect(!intro.takePresentation(.init(needsAccessibility: true)))
            #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
            #expect(!intro.takePresentation(openingWindow: true))
            #expect(defaults.string(forKey: "settingsAccent") == "blue")
            #expect(defaults.integer(forKey: "appearanceIntroVersion") == 1)
        }
    }

    @Test func grantingPermissionAllowsNextLaunch() throws {
        try isolated { defaults in
            let first = AppearanceIntro(defaults: defaults)
            first.prepare(preferenceKeys: [], hasStore: true)
            first.schedule(needsAccessibility: true)
            // Even if permission is already back when a delayed callback runs,
            // System Settings must keep focus until the user returns.
            #expect(!first.takePresentation())
            #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
            let next = AppearanceIntro(defaults: defaults)
            next.prepare(preferenceKeys: [], hasStore: true)
            #expect(next.takePresentation())
            #expect(defaults.integer(forKey: "appearanceIntroVersion") == 1)
        }
    }

    @Test func permissionRestoredWaitsForExplicitWindow() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(!intro.takePresentation(.init(needsAccessibility: true)))
            #expect(!intro.takePresentation())
            #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
            #expect(intro.takePresentation(.init(settingsVisible: true), openingWindow: true))
            #expect(!intro.takePresentation(openingWindow: true))
        }
    }

    @Test func existingSettingsOrMainWindowDefersAutomaticPresentation() throws {
        for visible in [AppearanceIntro.Context(settingsVisible: true), .init(mainVisible: true)] {
            try isolated { defaults in
                let intro = AppearanceIntro(defaults: defaults)
                intro.prepare(preferenceKeys: [], hasStore: true)
                #expect(!intro.takePresentation(visible))
                #expect(!intro.takePresentation())
                #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
                #expect(intro.takePresentation(visible, openingWindow: true))
            }
        }
    }

    @Test func firstWindowDuringLaunchDoesNotTriggerIntroOrLeaveTimerArmed() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(!intro.takePresentation(.init(mainVisible: true), openingWindow: true))
            // The user closes the window before the launch deadline.
            #expect(!intro.takePresentation())
            #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
            #expect(intro.takePresentation(.init(settingsVisible: true), openingWindow: true))
        }
    }

    @Test func visibleRelayBlocksLaunchAndExplicitWindow() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(!intro.takePresentation(.init(relayVisible: true)))
            #expect(!intro.takePresentation(.init(relayVisible: true), openingWindow: true))
            #expect(!intro.takePresentation())
            #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
            #expect(intro.takePresentation(openingWindow: true))
            #expect(!intro.takePresentation(openingWindow: true))
        }
    }

    @Test func windowOpenedBeforeLaunchSetupFinishesStillDefers() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            intro.windowOpened()
            #expect(!intro.takePresentation())
            #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
            #expect(intro.takePresentation(openingWindow: true))
        }
    }

    @Test func accessibilityOpensSystemSettingsDirectly() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            intro.observeInterruptions()
            var destinations: [URL] = []
            AccessibilityMonitor.shared.openAccessibilitySettings { url in
                #expect(!intro.takePresentation())
                destinations.append(url)
            }
            #expect(destinations.map(\.absoluteString) == [
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility"
            ])
        }
    }

    @Test func briefRelayOrPermissionHandoffSurvivesUntilNextWindow() throws {
        for name in [Notification.Name.relayPanelDidShow, .accessibilitySettingsWillOpen] {
            try isolated { defaults in
                let intro = AppearanceIntro(defaults: defaults)
                intro.prepare(preferenceKeys: [], hasStore: true)
                intro.observeInterruptions()
                NotificationCenter.default.post(name: name, object: nil)
                #expect(!intro.takePresentation())
                #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
                #expect(intro.takePresentation(openingWindow: true))
            }
        }
    }

    @Test func quickPanelFirstDefersUntilNextWindowEvenAfterFastPaste() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            intro.observeInterruptions()
            NotificationCenter.default.post(name: .quickPanelDidShow, object: nil)
            #expect(!intro.takePresentation())
            #expect(!intro.takePresentation(.init(quickPanelVisible: true), openingWindow: true))
            #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
            #expect(intro.takePresentation(openingWindow: true))
        }
    }

    @Test func choiceMadeWhileWaitingCancelsIntro() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(!intro.takePresentation(.init(quickPanelVisible: true)))
            defaults.set("teal", forKey: "settingsAccent")
            #expect(!intro.takePresentation(openingWindow: true))
            #expect(defaults.integer(forKey: "appearanceIntroVersion") == 1)
        }
    }

    @Test func interruptedUpgradeCanStillPresentOnce() throws {
        try isolated { defaults in
            let first = AppearanceIntro(defaults: defaults)
            first.prepare(preferenceKeys: [], hasStore: true)
            #expect(!first.takePresentation(.init(quickPanelVisible: true)))
            #expect(!first.takePresentation())
            let next = AppearanceIntro(defaults: defaults)
            next.prepare(preferenceKeys: [], hasStore: true)
            #expect(next.takePresentation())
            #expect(!next.takePresentation())
        }
    }

    @Test func firstPanelNotificationSurvivesImmediateDismissal() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: ["hotkeyKeyCode"], hasStore: false)
            intro.observeInterruptions()
            NotificationCenter.default.post(name: .quickPanelDidShow, object: nil)
            #expect(!intro.takePresentation())
            #expect(intro.takePresentation(openingWindow: true))
        }
    }

    @Test func confirmsEveryColorAndLayoutWithoutTouchingOtherPanelSettings() throws {
        for color in SettingsAccent.allCases {
            for mode in QuickPanelPresentation.allCases {
                try isolated { defaults in
                    defaults.set("top", forKey: QuickPanelSettings.shelfEdgeKey)
                    defaults.set("image,text", forKey: QuickPanelSettings.tabOrderKey)
                    let intro = AppearanceIntro(defaults: defaults)
                    intro.prepare(preferenceKeys: [], hasStore: true)
                    #expect(intro.includesShelfIntro)
                    #expect(intro.takePresentation())
                    #expect(intro.presentation == .window && intro.shelfAtTop)
                    intro.selection = color
                    intro.presentation = mode
                    #expect(defaults.object(forKey: QuickPanelSettings.presentationKey) == nil)
                    #expect(defaults.object(forKey: "settingsAccent") == nil)
                    intro.finish(confirm: true)
                    #expect(defaults.string(forKey: QuickPanelSettings.presentationKey) == mode.rawValue)
                    #expect(defaults.string(forKey: "settingsAccent") == color.rawValue)
                    #expect(defaults.string(forKey: QuickPanelSettings.shelfEdgeKey) == "top")
                    #expect(defaults.string(forKey: QuickPanelSettings.tabOrderKey) == "image,text")
                    #expect(!intro.includesShelfIntro)
                }
            }
        }
    }

    @Test func delayedAndManualPreviewsReadCurrentPreferencesAndCancelCleanly() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(!intro.takePresentation(.init(quickPanelVisible: true)))
            defaults.set("shelf", forKey: QuickPanelSettings.presentationKey)
            #expect(intro.takePresentation(openingWindow: true))
            #expect(intro.presentation == .shelf)
            intro.presentation = .list
            intro.selection = .pink
            intro.finish(confirm: false)
            #expect(defaults.string(forKey: QuickPanelSettings.presentationKey) == "shelf")
            #expect(defaults.object(forKey: "settingsAccent") == nil)
            defaults.set("teal", forKey: "settingsAccent")
            intro.loadPreview()
            #expect(intro.selection == .teal && intro.presentation == .shelf)
            intro.presentation = .window
            intro.selection = .blue
            intro.finish(confirm: false)
            intro.loadPreview()
            #expect(intro.selection == .teal && intro.presentation == .shelf)
        }
    }

    @Test func changingOneChoicePreservesUpdatesMadeOutsideTheGuide() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.loadPreview()
            intro.selection = .purple
            defaults.set("shelf", forKey: QuickPanelSettings.presentationKey)
            intro.finish(confirm: true)
            #expect(defaults.string(forKey: QuickPanelSettings.presentationKey) == "shelf")
            #expect(defaults.string(forKey: "settingsAccent") == "purple")

            intro.loadPreview()
            intro.presentation = .list
            defaults.set("pink", forKey: "settingsAccent")
            intro.finish(confirm: true)
            #expect(defaults.string(forKey: "settingsAccent") == "pink")
            #expect(defaults.string(forKey: QuickPanelSettings.presentationKey) == "list")
        }
    }

    @Test func oneGuideCoversTheOldShelfIntroduction() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: ["hasCompletedOnboarding"], hasStore: true)
            #expect(ShelfIntro.launchAction(seen: false, hasCompletedOnboarding: true,
                                            needsAccessibility: false, includedInGuide: intro.includesShelfIntro) == .nothing)
            #expect(!intro.takePresentation(.init(needsAccessibility: true)))
            #expect(defaults.object(forKey: ShelfIntro.seenKey) == nil)
            #expect(intro.takePresentation(openingWindow: true))
            #expect(defaults.bool(forKey: ShelfIntro.seenKey))
            #expect(!intro.takePresentation(openingWindow: true))
        }
    }

    @Test func titlebarDoesNotAddASecondTopMargin() throws {
        _ = NSApplication.shared
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            let view = AppearanceIntroView(intro: intro, onFinish: { _ in })
            let host = NSHostingController(rootView: AnyView(view))
            let expected = host.view.fittingSize
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: expected),
                                  styleMask: [.titled, .closable, .fullSizeContentView],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = host
            window.setContentSize(expected)
            AppearanceIntro.configureWindow(window)
            window.setFrameOrigin(CGPoint(x: -12_000, y: -12_000))
            window.orderBack(nil)
            defer { window.close() }
            window.displayIfNeeded()
            #expect(host.view.fittingSize.height == expected.height)
        }
    }

    @Test func guideStartsWithTheSavedLayout() throws {
        _ = NSApplication.shared
        try isolated { defaults in
            var images = Set<Data>()
            for mode in QuickPanelPresentation.allCases {
                defaults.removeObject(forKey: "appearanceIntroVersion")
                defaults.set(mode.rawValue, forKey: QuickPanelSettings.presentationKey)
                let intro = AppearanceIntro(defaults: defaults)
                intro.prepare(preferenceKeys: [], hasStore: true)
                #expect(intro.takePresentation())
                let host = NSHostingView(rootView: AppearanceIntroView(intro: intro, onFinish: { _ in }))
                #expect(intro.presentation == mode)
                let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                      styleMask: .borderless, backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.setFrameOrigin(CGPoint(x: -12_000, y: -12_000))
                window.contentView = host
                window.orderBack(nil)
                defer { window.close() }
                window.displayIfNeeded()
                let sample = NSRect(x: 100, y: host.bounds.height - 180, width: host.bounds.width - 200, height: 150)
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: sample))
                host.cacheDisplay(in: sample, to: rep)
                images.insert(try #require(rep.representation(using: .png, properties: [:])))
                intro.finish(confirm: false)
                #expect(defaults.string(forKey: QuickPanelSettings.presentationKey) == mode.rawValue)
            }
            #expect(images.count == QuickPanelPresentation.allCases.count)
        }
    }

    @Test func allLivePreviewsDoNotChangePreferences() throws {
        _ = NSApplication.shared
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(intro.takePresentation())
            for scheme in [ColorScheme.light, .dark] {
                var images = Set<Data>()
                for accent in SettingsAccent.allCases {
                    intro.selection = accent
                    let view = AppearanceIntroView(intro: intro, onFinish: { _ in })
                        .environment(\.colorScheme, scheme)
                    let host = NSHostingView(rootView: view)
                    let size = host.fittingSize
                    #expect(size.width == AppearanceIntroView.width)
                    #expect((350...550).contains(size.height))
                    // Glass-backed controls need a window. Compare just the preview area,
                    // so changing the swatch checkmark alone cannot pass this test.
                    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                          styleMask: .borderless, backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.setFrameOrigin(CGPoint(x: -12000, y: -12000))
                    window.contentView = host
                    window.orderFront(nil)
                    defer { window.orderOut(nil); window.contentView = nil; window.close() }
                    window.displayIfNeeded()
                    let sample = NSRect(x: 32, y: size.height / 2 - 55, width: size.width - 64, height: 110)
                    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: sample))
                    host.cacheDisplay(in: sample, to: rep)
                    images.insert(try #require(rep.representation(using: .png, properties: [:])))
                }
                #expect(images.count == SettingsAccent.allCases.count)
                #expect(defaults.object(forKey: "settingsAccent") == nil)
            }
        }
    }

    @Test func artLoadsOnlyOncePerRequestedLayer() throws {
        let cache = SettingsArtworkCache()
        #expect(cache.loaded.isEmpty)
        let photo = try #require(cache.image(for: .photo))
        #expect(cache.image(for: .photo) === photo)
        #expect(Set(cache.loaded.keys) == [.photo])
    }
}
