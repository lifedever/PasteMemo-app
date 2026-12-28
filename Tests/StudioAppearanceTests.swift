import AppKit
import SwiftUI
import SwiftData
import Testing
@testable import PasteMemo

@Suite("Studio appearance")
@MainActor
struct StudioAppearanceTests {
    @Test("All seven accent values work with the same preference and either appearance")
    func accents() throws {
        let key = "StudioAppearanceTests." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: key))
        defer { prefs.removePersistentDomain(forName: key) }
        let stored = AppStorage(wrappedValue: SettingsAccent.orange, "settingsAccent", store: prefs)
        #expect(stored.wrappedValue == .orange)
        #expect(SettingsAccent.allCases.map(\.rawValue) == ["orange", "blue", "purple", "pink", "teal", "graphite", "nativeClear"])
        var colors = Set<Int>()
        for accent in SettingsAccent.allCases {
            prefs.set(accent.rawValue, forKey: "settingsAccent")
            #expect(stored.wrappedValue == accent)
            #expect(accent.paper.light != accent.paper.dark)
            #expect(accent.ink(dark: false) != accent.ink(dark: true))
            colors.insert(accent.paper.middle)
        }
        #expect(colors.count == SettingsAccent.allCases.count)
    }

    @Test func nativeClearUsesNeutralSelection() {
        let accent = SettingsAccent.nativeClear
        for glass in [true, false] {
            #expect(accent.selectionTint(dark: false, glass: glass) == Color.black.opacity(0.07))
            #expect(accent.selectionTint(dark: true, glass: glass) == Color.white.opacity(0.14))
        }
        #expect(accent.ink(dark: false) == Color.black)
        #expect(accent.ink(dark: true) == Color.pm(0xffffff))
    }

    @Test("Mouse and keyboard samples stay inside the photograph in the bundled layer")
    func photo() throws {
        let p = BannerPhoto.clamp(CGPoint(x: -3, y: 90))
        #expect(p == CGPoint(x: 0, y: 87.75))
        #expect(BannerPhoto.clamp(CGPoint(x: 122, y: -3)) == CGPoint(x: 118.75, y: 0))
        #expect(BannerPhoto.sourcePoint(CGPoint(x: 59.5, y: 49)) == CGPoint(x: 77.5, y: 107))
        let sky = try #require(BannerPhoto.sample(CGPoint(x: 25, y: 7)))
        let sun = try #require(BannerPhoto.sample(CGPoint(x: 69, y: 34)))
        #expect(sky != sun)
        #expect((sun >> 16) > 215)
        #expect((sun & 255) < (sun >> 16))
    }

    @Test("Appearance and monitoring state leave the switch and the banner geometry intact")
    func controls() {
        _ = NSApplication.shared
        for scheme in [ColorScheme.light, .dark] {
            for selected in [false, true] {
                let thumb = Toggle(isOn: .constant(selected)) { EmptyView() }
                    .toggleStyle(SettingsSwitch(compact: true))
                    .environment(\.colorScheme, scheme)
                let size = NSHostingView(rootView: thumb).fittingSize
                #expect(size.height == 22)
                #expect(size.width == 40)
                let banner = BannerIllustration(enabled: selected)
                    .frame(width: 324, height: 198)
                    .environment(\.colorScheme, scheme)
                #expect(NSHostingView(rootView: banner).fittingSize == CGSize(width: 324, height: 198))
            }
        }
    }

    @Test("Changing accents leaves the dimensions and data of history, shelf and relay rows intact")
    func rowMetrics() throws {
        _ = NSApplication.shared
        let schema = Schema([ClipItem.self, SmartGroup.self, AutomationRule.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let clip = ClipItem(content: "PasteMemo", contentType: .text)
        container.mainContext.insert(clip)
        try container.mainContext.save()
        let id = clip.persistentModelID
        var relay = RelayItem(content: clip.content)
        relay.state = .current
        var baseline: CGSize?
        for accent in SettingsAccent.allCases {
            let rows = VStack(spacing: 0) {
                ClipItemListRow(item: clip, isSelected: true)
                QuickClipRow(item: clip, isSelected: true, compact: true, pickNumber: 1)
                QuickClipRow(item: clip, isSelected: true, compact: false)
                ShelfCardView(item: clip, isFocused: true, isPicked: true, pickOrder: 1)
                RelayRow(item: relay, previewRule: nil)
            }
            .frame(width: 318)
            .environment(\.studioAccent, accent)
            .modelContainer(container)
            let size = NSHostingView(rootView: rows).fittingSize
            if let baseline { #expect(size == baseline) } else { baseline = size }
            #expect(size.height > ShelfCardMetrics.height)
        }
        #expect(clip.persistentModelID == id && clip.content == relay.content)
        #expect(!container.mainContext.hasChanges)
    }
}
