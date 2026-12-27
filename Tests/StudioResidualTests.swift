import AppKit
import Testing
@testable import PasteMemo

@MainActor
struct StudioResidualTests {
    @Test func sensitiveRoutes() {
        let monitor = OptionKeyMonitor.shared
        let old = monitor.isOptionPressed
        defer { monitor.isOptionPressed = old }
        let helper = QuickLookHelper.shared
        let text = ClipItem(content: "private", contentType: .text)
        let image = ClipItem(content: "[Image]", contentType: .image)
        image.imageData = Data([1])
        for item in [text, image] {
            item.isSensitive = true
            monitor.isOptionPressed = false
            #expect(!helper.canPreview(item: item))
            #expect(!helper.canOpenInPreviewApp(item: item))
            monitor.isOptionPressed = true
            #expect(helper.canPreview(item: item))
            monitor.isOptionPressed = false
            item.isSensitive = false
            #expect(helper.canPreview(item: item))
        }
    }

    @Test func revealIsScopedAndRechecked() {
        let helper = QuickLookHelper.shared
        let reveal = PreviewReveal()
        let a = ClipItem(content: "secret", contentType: .text)
        let b = ClipItem(content: "[Image]", contentType: .image)
        b.imageData = Data([1])
        a.isSensitive = true
        b.isSensitive = true
        reveal.itemID = a.itemID
        #expect(helper.previewRoute(for: a, reveal: reveal) == .quickLook)
        #expect(helper.previewRoute(for: a, reveal: PreviewReveal()) == nil)
        #expect(helper.previewRoute(for: b, reveal: reveal) == nil)
        reveal.itemID = b.itemID
        reveal.hide(a.itemID)
        #expect(helper.previewRoute(for: b, reveal: reveal) == .previewApp)
        #expect(!helper.allowsPreview(a, reveal: reveal))
        reveal.hide(b.itemID)
        #expect(helper.previewRoute(for: b, reveal: reveal) == nil)
    }

    @Test func commandOChecksBeforeResolvingDestination() throws {
        let helper = QuickLookHelper.shared
        let reveal = PreviewReveal()
        let link = try #require(URL(string: "https://example.invalid/"))
        let routes: [(ClipItem, QuickLookHelper.OpenRoute)] = [
            (ClipItem(content: link.absoluteString, contentType: .link), .link(link)),
            (ClipItem(content: "/", contentType: .file), .finder("/")),
            (ClipItem(content: "message", contentType: .text), .quickLook)
        ]
        for (item, expected) in routes {
            #expect(helper.openRoute(for: item) == expected)
            item.isSensitive = true
            #expect(helper.openRoute(for: item, reveal: reveal) == nil)
            reveal.itemID = item.itemID
            #expect(helper.openRoute(for: item, reveal: reveal) == expected)
        }
    }

    @Test func resetOption() {
        let monitor = OptionKeyMonitor.shared
        let old = monitor.isOptionPressed
        defer { monitor.isOptionPressed = old }
        for name: Notification.Name in [.quickPanelWillDismiss, .quickPanelPinnedResignKey,
                                        NSApplication.didResignActiveNotification] {
            monitor.isOptionPressed = true
            NotificationCenter.default.post(name: name, object: nil)
            #expect(!monitor.isOptionPressed)
        }
    }
}
