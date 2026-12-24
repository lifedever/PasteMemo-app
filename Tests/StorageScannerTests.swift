import AppKit
import Foundation
import SwiftData
import Testing
@testable import PasteMemo

@Suite("StorageScanner", .serialized)
@MainActor
struct StorageScannerTests {
    private func makeStore() throws -> (container: ModelContainer, locations: StorageScanner.Locations, root: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("StorageScannerTests-\(UUID().uuidString)")
        let originals = root.appendingPathComponent("Originals")
        let backups = root.appendingPathComponent("backups")
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true)
        let store = root.appendingPathComponent("PasteMemo.store")
        let schema = Schema([ClipItem.self, AutomationRule.self, SmartGroup.self])
        let container = try ModelContainer(for: schema, configurations: [ModelConfiguration(url: store)])
        return (container, .init(store: store, originals: originals, backups: backups), root)
    }

    @Test("Sizes come from inline blobs, external blobs and cached originals; flags and sources carry over")
    func scan() throws {
        let (container, locations, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let context = container.mainContext

        let originalPath = locations.originals.appendingPathComponent("A.tiff").path
        try Data(count: 4_000).write(to: URL(fileURLWithPath: originalPath))
        try Data(count: 1_234).write(to: locations.backups!.appendingPathComponent("PasteMemo-backup-1-x.pastememo"))
        try Data(count: 9_999).write(to: locations.backups!.appendingPathComponent("unrelated.zip"))

        let screenshot = ClipItem(content: "[Image]", contentType: .image, imageData: Data(count: 300),
                                  originalImageFilePath: originalPath, sourceApp: "微信", sourceAppBundleID: "com.tencent.xinWeChat")
        // Large enough for Core Data to move it into _EXTERNAL_DATA.
        let photo = ClipItem(content: "/Users/me/Pictures/a.png", contentType: .image, imageData: Data(count: 600_000),
                             sourceApp: "访达", isPinned: true)
        let note = ClipItem(content: "你好", contentType: .text, sourceApp: nil)
        note.groupName = "收藏夹"
        let group = SmartGroup(name: "收藏夹")
        group.preservesItems = true
        [screenshot, photo, note].forEach(context.insert)
        context.insert(group)
        try context.save()

        let snapshot = try #require(StorageScanner.scan(locations))
        let byID = Dictionary(uniqueKeysWithValues: snapshot.records.map { ($0.id, $0) })

        let shot = try #require(byID[screenshot.itemID])
        #expect(shot.previewBytes == 300)
        #expect(shot.originalBytes == 4_000)
        #expect(shot.bytes == 4_307)
        #expect(shot.category == .image && shot.sourceName == "微信" && !shot.isProtected)

        let pinned = try #require(byID[photo.itemID])
        #expect(pinned.previewBytes == 600_000)
        #expect(pinned.isProtected)

        let text = try #require(byID[note.itemID])
        #expect(text.textBytes == Int64("你好".utf8.count))
        #expect(text.sourceName == nil && text.isProtected)

        #expect(snapshot.bundleIDs["微信"] == "com.tencent.xinWeChat")
        #expect(snapshot.tiffOriginals.map(\.itemID) == [screenshot.itemID])
        #expect(snapshot.breakdown.originals == 4_000)
        #expect(snapshot.breakdown.previews == 600_300)
        #expect(snapshot.breakdown.backups == 1_234)
        #expect(snapshot.breakdown.textAndIndex > 0)
    }

    @Test("Identical blobs sharing one external file are counted once; rows split it")
    func sharedExternalFile() throws {
        let (container, locations, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let bytes = Data((0..<600_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let first = ClipItem(content: "[Image]", contentType: .image, imageData: bytes, sourceApp: "Chrome")
        let second = ClipItem(content: "[Image]", contentType: .image, imageData: bytes, sourceApp: "Chrome")
        container.mainContext.insert(first)
        container.mainContext.insert(second)
        try container.mainContext.save()

        let snapshot = try #require(StorageScanner.scan(locations))
        let externalOnDisk = StorageScanner.fileSizes(in: locations.externalData).values.reduce(0, +)
        let perRecord = snapshot.records.map(\.previewBytes).reduce(0, +)
        // Whether or not Core Data shared the file here, the totals must match what's on disk.
        #expect(snapshot.breakdown.previews == externalOnDisk)
        #expect(abs(perRecord - snapshot.breakdown.previews) <= 1)
    }

    @Test("Five exact sizes include inline and external data, cached originals and favicons")
    func itemBreakdown() throws {
        let (container, locations, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = locations.originals.appendingPathComponent("clip.png")
        try Data(count: 321).write(to: original)
        let clip = ClipItem(content: "正文", contentType: .mixed, imageData: Data(count: 50),
                            originalImageFilePath: original.path, richTextData: Data(count: 600_000),
                            richTextType: "html", pasteboardSnapshot: Data(count: 87))
        clip.ocrText = "OCR"
        clip.smsMessageText = "短信"
        clip.faviconData = Data(count: 20)
        let link = ClipItem(content: "https://example.org", contentType: .link, richTextData: Data(count: 42),
                            richTextType: "rtf", pasteboardSnapshot: Data(repeating: 1, count: 650_000))
        let file = ClipItem(content: "/tmp/example.txt", contentType: .file)
        let plain = ClipItem(content: "短文本")
        let url = ClipItem(content: "https://example.org/plain", contentType: .link)
        [clip, link, file, plain, url].forEach(container.mainContext.insert)
        try container.mainContext.save()
        let scan = try #require(StorageScanner.scan(locations))
        #expect(scan.records.count == 5)
        let rows = Dictionary(uniqueKeysWithValues: scan.records.map { ($0.id, $0) })
        let row = try #require(rows[clip.itemID])
        #expect(row.textBytes == Int64("正文OCR短信".utf8.count))
        #expect(row.richTextBytes == 600_000)
        #expect(row.snapshotBytes == 87)
        #expect(row.previewBytes == 70)
        #expect(row.originalBytes == 321)
        #expect(row.bytes == 600_493)
        let second = try #require(rows[link.itemID])
        #expect(second.richTextBytes == 42 && second.snapshotBytes == 650_000)
        #expect(second.bytes == 650_042 + Int64(link.content.utf8.count))
        for item in [file, plain, url] {
            #expect(rows[item.itemID]?.bytes == Int64(item.content.utf8.count))
        }
        #expect(scan.breakdown.richText == 1_250_129)
    }

    @Test("Captured formats survive SwiftData and contribute only their actual byte counts")
    func capturedLinkRoundTrip() throws {
        let (container, locations, root) = try makeStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let url = "https://example.org/selection"
        let html = Data(("<b>" + url + "</b><!--" + String(repeating: "a", count: 800_000) + "-->").utf8)
        let extra = NSPasteboard.PasteboardType("org.example.selection")
        let custom = Data([1, 2, 3])
        board.clearContents()
        board.setString(url, forType: .string)
        board.setData(html, forType: .html)
        board.setData(custom, forType: extra)
        let manager = ClipboardManager.shared
        let captured = try #require(manager.captureCurrentClipboard(from: board))
        captured.faviconData = Data(count: 72)
        container.mainContext.insert(captured)
        try container.mainContext.save()
        let fresh = ModelContext(container)
        let stored = try #require(fresh.fetch(FetchDescriptor<ClipItem>()).first)
        let row = try #require(StorageScanner.scan(locations)?.records.first)
        let supplemental = try #require(stored.pasteboardSnapshot)
        #expect(row.richTextBytes == Int64(html.count))
        #expect(row.snapshotBytes == Int64(supplemental.count))
        #expect(row.snapshotBytes < 1024)
        #expect(row.previewBytes == 72)
        #expect(row.bytes == Int64(url.utf8.count + html.count + supplemental.count + 72))
        board.clearContents()
        manager.fill(board, with: stored, targetApp: nil)
        #expect(board.string(forType: .string) == url)
        #expect(board.data(forType: .html) == html)
        #expect(board.data(forType: extra) == custom)
        #expect(stored.faviconData?.count == 72)
    }

    @Test("A missing store scans as nil instead of an empty snapshot")
    func missingStore() {
        let nowhere = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString)")
        let locations = StorageScanner.Locations(
            store: nowhere.appendingPathComponent("PasteMemo.store"), originals: nowhere, backups: nil
        )
        #expect(StorageScanner.scan(locations) == nil)
    }
}
