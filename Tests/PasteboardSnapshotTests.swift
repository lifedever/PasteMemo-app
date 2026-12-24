import AppKit
import SwiftData
import Testing
@testable import PasteMemo

@Suite("Clipboard capture and paste (#102)")
@MainActor
struct PasteboardSnapshotTests {
    private typealias Flavor = NSPasteboard.PasteboardType
    private let manager = ClipboardManager.shared
    private let url = "https://example.org/project"
    private let tags = Flavor("com.trolltech.anymime.application--x-td-field-tags")
    private let archive = Flavor("com.apple.webarchive")

    private func capture(_ text: String, _ formats: [Flavor: Data] = [:]) throws -> ClipItem {
        let source = NSPasteboard.withUniqueName()
        defer { source.releaseGlobally() }
        source.clearContents()
        #expect(source.setString(text, forType: .string))
        for (type, data) in formats { #expect(source.setData(data, forType: type)) }
        return try #require(manager.captureCurrentClipboard(from: source))
    }

    private func snapshot(_ clip: ClipItem) throws -> [String: Data] {
        guard let data = clip.pasteboardSnapshot else { return [:] }
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        return try #require(plist as? [String: Data])
    }

    private func checkPaste(_ clip: ClipItem, text: String, formats: [Flavor: Data],
                            absent: [Flavor] = []) throws {
        let dest = NSPasteboard.withUniqueName()
        defer { dest.releaseGlobally() }
        dest.clearContents()
        manager.fill(dest, with: clip, targetApp: nil)
        #expect(dest.string(forType: .string) == text)
        for (type, bytes) in formats { #expect(dest.data(forType: type) == bytes) }
        for type in absent { #expect(dest.types?.contains(type) == false) }
    }

    @Test func plainTextAndURL() throws {
        for (text, kind) in [("普通文本", ClipContentType.text), (url, .link)] {
            let clip = try capture(text)
            #expect(clip.contentType == kind)
            #expect(clip.content == text)
            #expect(clip.richTextData == nil && clip.pasteboardSnapshot == nil)
            #expect(clip.imageData == nil && clip.faviconData == nil)
            try checkPaste(clip, text: text, formats: [:])
        }
        let link = try capture(url, [.URL: Data(url.utf8)])
        #expect(link.contentType == .link)
        #expect(link.richTextData == nil && (link.pasteboardSnapshot?.count ?? 0) < 2048)
        try checkPaste(link, text: url, formats: [.URL: Data(url.utf8)])
    }

    @Test func largeHTMLAndRTFAreStoredOnce() throws {
        let padding = String(repeating: "x", count: 1_000_000)
        for (text, type, payload) in [
            ("hello", Flavor.html, "<b>hello</b><!--\(padding)-->"),
            (url, .html, "<a href='\(url)'>\(url)</a><!--\(padding)-->"),
            ("hello", .rtf, "{\\rtf1 hello{\\*\\comment \(padding)}}")
        ] {
            let bytes = Data(payload.utf8)
            let clip = try capture(text, [type: bytes])
            let extras = try snapshot(clip)
            let total = clip.content.utf8.count + (clip.richTextData?.count ?? 0) + (clip.pasteboardSnapshot?.count ?? 0)
            #expect(clip.richTextData == bytes)
            #expect(!extras.values.contains(bytes))
            #expect(extras[Flavor.string.rawValue] == nil)
            #expect(total < bytes.count + 1024)
            try checkPaste(clip, text: text, formats: [type: bytes])
        }
    }

    @Test func safariLinkAndArchive() throws {
        let html = Data("<a href='\(url)'>project</a>".utf8)
        let web = try PropertyListSerialization.data(fromPropertyList: [
            "WebMainResource": ["WebResourceData": html, "WebResourceURL": url],
            "WebSubresources": [["WebResourceData": Data(count: 512_000), "WebResourceURL": url + "/a.png"]]
        ], format: .binary, options: 0)
        let formats: [Flavor: Data] = [.html: html, archive: web, .URL: Data(url.utf8)]
        let clip = try capture(url, formats)
        #expect(clip.contentType == .link)
        let extras = try snapshot(clip)
        #expect(extras[archive.rawValue] == web)
        #expect(extras.values.filter { $0 == web }.count == 1)
        #expect(!extras.values.contains(html))
        try checkPaste(clip, text: url, formats: formats)
    }

    @Test func telegramAndWhitespace() throws {
        let formats = [tags: Data([1, 2, 3])]
        for text in ["🧡", "  🧡\n"] {
            let clip = try capture(text, formats)
            #expect(clip.content == "🧡")
            #expect(try snapshot(clip)[tags.rawValue] == formats[tags])
            try checkPaste(clip, text: text, formats: formats)
        }
    }

    @Test func wordBookmark() throws {
        let rtf = Data("{\\rtf1 hello}".utf8)
        let link = Flavor("com.microsoft.LinkSource"), object = Flavor("com.microsoft.ObjectLink")
        let clip = try capture("hello", [.rtf: rtf, link: Data([1]), object: Data([2]), .pdf: Data([3])])
        let extras = try snapshot(clip)
        #expect(!extras.keys.contains { $0.hasPrefix("com.microsoft.") })
        #expect(extras[Flavor.pdf.rawValue] == nil)
        try checkPaste(clip, text: "hello", formats: [.rtf: rtf], absent: [link, object, .pdf])
        let normal = try capture("hello", [.rtf: rtf, .pdf: Data([3])])
        try checkPaste(normal, text: "hello", formats: [.rtf: rtf, .pdf: Data([3])])
    }

    @Test func excelTableAndImage() throws {
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let formats: [Flavor: Data] = [.html: Data("<table><tr><td>A</td></tr></table>".utf8),
                                      .rtf: Data("{\\rtf1 A}".utf8), .png: png]
        let clip = try capture("A", formats)
        let extras = try snapshot(clip)
        #expect(extras[Flavor.rtf.rawValue] == formats[.rtf])
        #expect(extras[Flavor.png.rawValue] == png)
        #expect(extras[Flavor.tiff.rawValue] == nil)
        try checkPaste(clip, text: "A", formats: formats)
        let dest = NSPasteboard.withUniqueName()
        defer { dest.releaseGlobally() }
        dest.clearContents()
        manager.fill(dest, with: clip, targetApp: nil)
        let regenerated = try #require(dest.data(forType: .tiff))
        #expect(NSBitmapImageRep(data: regenerated)?.pixelsWide == 1)
    }

    @Test func oldFullSnapshotTakesPrecedence() throws {
        let formats: [Flavor: Data] = [.html: Data("<b>old</b>".utf8), .rtf: Data("{\\rtf1 old}".utf8), tags: Data([42])]
        var full = Dictionary(uniqueKeysWithValues: formats.map { ($0.key.rawValue, $0.value) })
        full[Flavor.string.rawValue] = Data(" old ".utf8)
        let data = try PropertyListSerialization.data(fromPropertyList: full, format: .binary, options: 0)
        let clip = ClipItem(content: "old", richTextData: Data("other".utf8), richTextType: "html", pasteboardSnapshot: data)
        try checkPaste(clip, text: " old ", formats: formats)
    }

    @Test func explicitTIFFAndRTFD() throws {
        let text = NSAttributedString(string: "rich")
        let rtfd = try text.data(from: NSRange(location: 0, length: text.length),
                                 documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])
        let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let tiff = try #require(image.tiffRepresentation)
        let png = try #require(image.representation(using: .png, properties: [:]))
        let formats: [Flavor: Data] = [.rtfd: rtfd, .html: Data("<i>rich</i>".utf8), .png: png, .tiff: tiff]
        let clip = try capture("rich", formats)
        #expect(clip.richTextType == "rtfd" && clip.richTextData == rtfd)
        let extras = try snapshot(clip)
        #expect(!extras.values.contains(rtfd))
        #expect(extras[Flavor.tiff.rawValue] == tiff)
        try checkPaste(clip, text: "rich", formats: formats)
    }

    @Test func consecutiveURLReCopyAndRelay() throws {
        let container = try ModelContainer(for: ClipItem.self, SmartGroup.self, AutomationRule.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let html = Data("<a>project</a>".utf8)
        let existing = try capture(url, [.html: html, tags: Data(count: 600_000)])
        existing.faviconData = Data([7, 8])
        context.insert(existing)
        try context.save()
        let plain = try capture(url)
        #expect(manager.reuseLatestDuplicate(of: plain, isSMSCodeWrite: false, in: context))
        #expect(existing.richTextData == nil && existing.richTextType == nil && existing.pasteboardSnapshot == nil)
        #expect(existing.faviconData == Data([7, 8]))
        try checkPaste(existing, text: url, formats: [:], absent: [.html, tags])
        for formats in [[Flavor.html: html], [.html: html, tags: Data([5])]] {
            let fresh = try capture(url, formats)
            #expect(manager.reuseLatestDuplicate(of: fresh, isSMSCodeWrite: false, in: context))
            #expect(existing.faviconData == Data([7, 8]))
            try checkPaste(existing, text: url, formats: formats)
            let item = try #require(RelayItem.from(existing))
            let dest = NSPasteboard.withUniqueName()
            defer { dest.releaseGlobally() }
            #expect(manager.restorePasteboardSnapshot(item.pasteboardSnapshot, to: dest, content: item.content,
                richTextData: item.richTextData, richTextType: item.richTextType))
            #expect(dest.string(forType: .string) == url)
            for (type, bytes) in formats { #expect(dest.data(forType: type) == bytes) }
        }
        #expect(try context.fetchCount(FetchDescriptor<ClipItem>()) == 1)
    }

    @Test func filesAndImagesKeepTheirPasteRoutes() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".txt")
        try Data("file".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        #expect(board.writeObjects([file as NSURL]))
        let clip = try #require(manager.captureCurrentClipboard(from: board))
        #expect(clip.contentType.isFileBased && clip.content == file.path)
        #expect(clip.pasteboardSnapshot == nil && clip.richTextData == nil)
        board.clearContents()
        manager.fill(board, with: clip, targetApp: nil)
        #expect(board.string(forType: .fileURL) == file.absoluteString)
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let image = ClipItem(content: "[Image]", contentType: .image, imageData: png)
        board.clearContents()
        manager.fill(board, with: image, targetApp: nil)
        let pasted = try #require(NSImage(pasteboard: board))
        #expect(pasted.size == NSSize(width: 1, height: 1))
        #expect(board.string(forType: .string) == nil)
    }

    @Test func changedDisplayTextKeepsSourceFormats() throws {
        let container = try ModelContainer(for: ClipItem.self, SmartGroup.self, AutomationRule.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let formats = [Flavor.html: Data("<b>hello</b>".utf8), tags: Data([1])]
        let clip = try capture("hello", formats)
        manager.applyAutomationActions([.uppercased], processed: "HELLO", to: clip,
                                       writeBack: false, context: container.mainContext)
        #expect(clip.content == "HELLO")
        try checkPaste(clip, text: "hello", formats: formats)

        let longText = String(repeating: "a", count: 2_100_000)
        let rich = Data(("<b>" + longText + "</b>").utf8)
        let longClip = ClipItem(content: longText, richTextData: rich, richTextType: "html")
        let relay = try #require(RelayItem.from(longClip))
        #expect(relay.content.count < longText.count)
        let result = RelayRecirculation.recirculate(relay, originalIndex: 0, context: container.mainContext)
        let id = try #require(result.insertedClipID)
        let restored = try #require(container.mainContext.model(for: id) as? ClipItem)
        try checkPaste(restored, text: longText, formats: [.html: rich])
    }
}
