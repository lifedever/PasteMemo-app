import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import PasteMemo

@MainActor
struct ClipRowIconTests {
    // Sample the leading tile after SwiftUI color effects, independently of the selection fill.
    private func hasColor(_ view: some View, size: Int, scheme: ColorScheme, label: String = "relay") throws -> Bool {
        let renderer = ImageRenderer(content: view
            .frame(width: 340, height: 50, alignment: .leading)
            .background(scheme == .dark ? Color.black : Color.white)
            .environment(\.colorScheme, scheme))
        renderer.scale = 2
        let rep = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        let scale = rep.pixelsWide / 340
        var hasInk = false
        for y in (25 - size / 2)..<(25 + size / 2) {
            for x in 0..<size {
                guard let c = rep.colorAt(x: x * scale, y: y * scale)?.usingColorSpace(.sRGB) else { continue }
                let r = c.redComponent, g = c.greenComponent, b = c.blueComponent
                if max(r, g, b) - min(r, g, b) > 0.045 { return true }
                if scheme == .dark ? r > 0.2 : r < 0.8 { hasInk = true }
            }
        }
        #expect(hasInk, "\(label), \(size), \(scheme)")
        return false
    }

    @Test("History icons are neutral while samples and actual thumbnails retain color")
    func leadingIcons() async throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let red = NSImage(size: NSSize(width: 32, height: 32), flipped: false) { rect in
            NSColor.red.setFill()
            rect.fill()
            return true
        }
        let data = try #require(red.tiffRepresentation)
        func clip(_ type: ClipContentType, _ text: String = "Example") -> ClipItem {
            let item = ClipItem(content: text, contentType: type)
            db.mainContext.insert(item)
            return item
        }
        let sensitive = clip(.text)
        sensitive.isSensitive = true
        let site = clip(.link, "https://example.invalid/favicon-test")
        site.faviconData = data
        let image = clip(.image, "[Image]")
        image.imageData = data
        // ImageRenderer 只采一帧。先挂载真实行，等后台缩略图完成再核对各布局的颜色。
        let host = NSHostingView(rootView: ClipRow(item: image).frame(width: 340, height: 50).modelContainer(db))
        let window = NSWindow(contentRect: NSRect(x: -12000, y: -12000, width: 340, height: 50),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil; window.close() }
        let deadline = ContinuousClock.now + .seconds(2)
        while ImageCache.shared.cachedThumbnail(for: image.itemID, size: 36) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ImageCache.shared.cachedThumbnail(for: image.itemID, size: 36) != nil)
        let sms = clip(.text)
        sms.smsMessageText = "Example"
        let agent = clip(.text)
        agent.agentSource = "Example"
        let pinned = clip(.text)
        pinned.isPinned = true
        let icons = [clip(.code), clip(.link, "https://example.invalid"), site, sensitive,
                     clip(.mixed), clip(.text), clip(.file, "/"), clip(.file, "/one.txt\n/two.txt"),
                     sms, agent, pinned]
        let samples = [clip(.color, "#FF0000"), image]
        for scheme: ColorScheme in [.light, .dark] {
            for (layout, size) in [(ClipRow.Layout.standard, 36), (.quick, 36), (.compact, 26)] {
                for item in icons + samples {
                    let row = ClipRow(item: item, layout: layout)
                    let colored = try hasColor(row.modelContainer(db), size: size, scheme: scheme, label: item.content)
                    #expect(colored == samples.contains(item), "\(item.contentType), \(size), \(scheme)")
                }
            }
            let relay = RelayThumbnail(item: RelayItem(content: "Example"), size: 24)
            let colored = try hasColor(relay, size: 24, scheme: scheme)
            #expect(!colored)
        }
    }
}
