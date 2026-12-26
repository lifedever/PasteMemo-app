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
                #expect(intro.takePresentation(panelVisible: false))
                #expect(intro.selection == .orange)
            }
        }
    }

    @Test func freshInstallStaysSilentAfterOnboarding() throws {
        try isolated { defaults in
            let first = AppearanceIntro(defaults: defaults)
            first.prepare(preferenceKeys: ["NSLanguages", "AppleLanguages"], hasStore: false)
            #expect(!first.takePresentation(panelVisible: false))
            #expect(defaults.integer(forKey: "appearanceIntroVersion") == 1)
            let next = AppearanceIntro(defaults: defaults)
            next.prepare(preferenceKeys: ["hasCompletedOnboarding"], hasStore: true)
            #expect(!next.takePresentation(panelVisible: false, openingWindow: true))
            #expect(defaults.object(forKey: "settingsAccent") == nil)
        }
    }

    @Test func explicitChoiceIncludingOrangeIsRespected() throws {
        for choice in SettingsAccent.allCases {
            try isolated { defaults in
                defaults.set(choice.rawValue, forKey: "settingsAccent")
                let intro = AppearanceIntro(defaults: defaults)
                intro.prepare(preferenceKeys: ["settingsAccent"], hasStore: true)
                #expect(!intro.takePresentation(panelVisible: false))
                #expect(defaults.integer(forKey: "appearanceIntroVersion") == 1)
                #expect(defaults.string(forKey: "settingsAccent") == choice.rawValue)
            }
        }
    }

    @Test func shownOnceEvenWhenClosedWithoutConfirming() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(intro.takePresentation(panelVisible: false))
            #expect(defaults.integer(forKey: "appearanceIntroVersion") == 1)
            #expect(!intro.takePresentation(panelVisible: false, openingWindow: true))
            let reopened = AppearanceIntro(defaults: defaults)
            reopened.prepare(preferenceKeys: [], hasStore: true)
            #expect(!reopened.takePresentation(panelVisible: false))
            #expect(defaults.object(forKey: "settingsAccent") == nil)
        }
    }

    @Test func laterDiscardsPreviewAndKeepsDefault() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(intro.takePresentation(panelVisible: false))
            intro.selection = .blue
            #expect(defaults.object(forKey: "settingsAccent") == nil)
            intro.finish(confirm: false)
            let choice = AppStorage(wrappedValue: SettingsAccent.orange, "settingsAccent", store: defaults)
            #expect(choice.wrappedValue == .orange)
            #expect(!intro.takePresentation(panelVisible: false))
        }
    }

    @Test func confirmPersistsOnlyTheSelectedColor() throws {
        for color in SettingsAccent.allCases {
            try isolated { defaults in
                let intro = AppearanceIntro(defaults: defaults)
                intro.prepare(preferenceKeys: [], hasStore: true)
                #expect(intro.takePresentation(panelVisible: false))
                intro.selection = color
                intro.finish(confirm: true)
                #expect(defaults.string(forKey: "settingsAccent") == color.rawValue)
            }
        }
    }

    @Test func quickPanelFirstDefersUntilNextWindowEvenAfterFastPaste() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            intro.panelWasShown()
            #expect(!intro.takePresentation(panelVisible: false))
            #expect(!intro.takePresentation(panelVisible: true, openingWindow: true))
            #expect(defaults.object(forKey: "appearanceIntroVersion") == nil)
            #expect(intro.takePresentation(panelVisible: false, openingWindow: true))
        }
    }

    @Test func choiceMadeWhileWaitingCancelsIntro() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(!intro.takePresentation(panelVisible: true))
            defaults.set("teal", forKey: "settingsAccent")
            #expect(!intro.takePresentation(panelVisible: false, openingWindow: true))
            #expect(defaults.integer(forKey: "appearanceIntroVersion") == 1)
        }
    }

    @Test func interruptedUpgradeCanStillPresentOnce() throws {
        try isolated { defaults in
            let first = AppearanceIntro(defaults: defaults)
            first.prepare(preferenceKeys: [], hasStore: true)
            #expect(!first.takePresentation(panelVisible: true))
            #expect(!first.takePresentation(panelVisible: false))
            let next = AppearanceIntro(defaults: defaults)
            next.prepare(preferenceKeys: [], hasStore: true)
            #expect(next.takePresentation(panelVisible: false))
            #expect(!next.takePresentation(panelVisible: false))
        }
    }

    @Test func firstPanelNotificationSurvivesImmediateDismissal() throws {
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: ["hotkeyKeyCode"], hasStore: false)
            intro.observePanel()
            NotificationCenter.default.post(name: .quickPanelDidShow, object: nil)
            #expect(!intro.takePresentation(panelVisible: false))
            #expect(intro.takePresentation(panelVisible: false, openingWindow: true))
        }
    }

    @Test func sixLivePreviewsDoNotChangePreferences() throws {
        _ = NSApplication.shared
        try isolated { defaults in
            let intro = AppearanceIntro(defaults: defaults)
            intro.prepare(preferenceKeys: [], hasStore: true)
            #expect(intro.takePresentation(panelVisible: false))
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
                #expect(images.count == 6)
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
