import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import PasteMemo

@MainActor
struct ClipRowLayoutTests {
    private func render(_ view: some View) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: view.frame(width: 340).background(Color.white)
            .environment(\.colorScheme, .light))
        renderer.scale = 1
        return NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    }

    // Vary only the timestamp. Compare rendered pixels instead of localized time strings.
    private func changedLines<V: View>(_ row: (ClipItem) -> V) throws -> [Int] {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "hello agent", contentType: .text)
        item.sourceApp = "Notes"
        db.mainContext.insert(item)
        let before = try render(row(item).modelContainer(db))
        item.lastUsedAt = Date(timeIntervalSinceNow: -259200)
        let after = try render(row(item).modelContainer(db))
        return (0..<before.pixelsHigh).filter { y in
            (175..<340).contains { x in before.colorAt(x: x, y: y) != after.colorAt(x: x, y: y) }
        }
    }

    @Test func imageRowsDoNotDecodeDuringLayout() async throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 120, pixelsHigh: 80,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        for layout in [ClipRow.Layout.standard, .quick, .compact] {
            let item = ClipItem(content: "[Image]", contentType: .image, imageData: data)
            db.mainContext.insert(item)
            let view = ClipRow(item: item, layout: layout).frame(height: 54).modelContainer(db)
            let before = try render(view)
            #expect(ImageCache.shared.cachedThumbnail(for: item.itemID, size: 36) == nil)
            await ImageCache.shared.thumbnailTask(for: data, key: item.itemID, size: 36).value
            #expect(ImageCache.shared.cachedThumbnail(for: item.itemID, size: 36) != nil)
            let after = try render(view)
            #expect(before.size == after.size)
            #expect(before.tiffRepresentation != after.tiffRepresentation)
        }
    }

    @Test func timeIsOnTitleLine() throws {
        let main = try changedLines { ClipRow(item: $0).frame(height: 57) }
        let quick = try changedLines { QuickClipRow(item: $0, isSelected: false) }
        #expect(!main.isEmpty && main.allSatisfy { $0 < 29 })
        #expect(!quick.isEmpty && quick.allSatisfy { $0 < 30 })
    }

    @Test func shortcutReplacesTime() throws {
        let normal = try changedLines {
            ShelfCardView(item: $0, isFocused: false, isPicked: false, pickOrder: nil)
        }
        #expect(!normal.isEmpty)
        for index: Int? in [1, nil] {
            let quick = try changedLines {
                QuickClipRow(item: $0, isSelected: false, accessory: .shortcut(index))
            }
            let shelf = try changedLines {
                ShelfCardView(item: $0, isFocused: false, isPicked: false, pickOrder: nil, accessory: .shortcut(index))
            }
            #expect(quick.isEmpty)
            #expect(shelf.isEmpty)
        }
    }

    @Test func shortcutIsVisibleEvenWithPickOrder() throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: String(repeating: "Example ", count: 10), contentType: .text)
        item.sourceApp = "Notes"
        db.mainContext.insert(item)
        for compact in [true, false] {
            func snapshot(_ index: Int?) throws -> NSBitmapImageRep {
                try render(QuickClipRow(item: item, isSelected: true, accessory: .shortcut(index),
                                        compact: compact, pickNumber: 2).modelContainer(db))
            }
            let one = try snapshot(1)
            let two = try snapshot(2)
            #expect(one.pixelsHigh == two.pixelsHigh)
            let differs = (0..<one.pixelsHigh).contains { y in
                (264..<315).contains { x in one.colorAt(x: x, y: y) != two.colorAt(x: x, y: y) }
            }
            #expect(differs)
        }
    }

    @Test func quickTitleStaysRegularWhenSelected() throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "PasteMemo 123", contentType: .text)
        item.sourceApp = "Notes"
        db.mainContext.insert(item)

        // Measure just the title, normalizing out the selected row's tinted background.
        func ink(_ image: NSBitmapImageRep, lines: Range<Int>) throws -> Double {
            var total = 0.0
            // The fill varies horizontally. Sample the empty strip above each column of glyphs.
            for x in 54..<190 {
                let background = try #require(image.colorAt(x: x, y: 2)?.usingColorSpace(.sRGB))
                for y in lines {
                    let color = try #require(image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                    total += Double(1 - color.redComponent / background.redComponent)
                }
            }
            return total
        }

        let suite = UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        for compact in [false, true] {
            let reference = try render(Text(item.content).font(.system(size: compact ? 15 : 14, weight: .regular))
                .frame(width: 272, height: 30, alignment: .leading).padding(.leading, 68))
            let regular = try ink(reference, lines: 0..<30)
            #expect(regular > 0)
            for accent in [nil] + SettingsAccent.allCases.map(Optional.some) {
                let selected = accent != nil
                prefs.set(accent?.rawValue, forKey: "settingsAccent")
                let image = try render(QuickClipRow(item: item, isSelected: selected, compact: compact)
                    .modelContainer(db).defaultAppStorage(prefs))
                let actual = try ink(image, lines: compact ? 4..<40 : 4..<30)
                #expect(abs(actual - regular) < regular * 0.05, "accent=\(String(describing: accent)), compact=\(compact), ink=\(actual), regular=\(regular)")
            }
        }
    }

    @Test func typeGlyphHasNoTile() throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "Example", contentType: .text)
        db.mainContext.insert(item)
        for compact in [true, false] {
            let image = try render(QuickClipRow(item: item, isSelected: false, compact: compact).modelContainer(db))
            // 两个取样点位于字形左边，一个在旧底板内，一个在底板外。
            let y = image.pixelsHigh / 2
            let outside = try #require(image.colorAt(x: 4, y: y))
            let inside = try #require(image.colorAt(x: compact ? 26 : 23, y: y))
            #expect(inside == outside)
        }
    }

    @Test func rowSpacing() throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "Example", contentType: .text)
        db.mainContext.insert(item)
        let regular = try render(QuickClipRow(item: item, isSelected: false).modelContainer(db))
        let compact = try render(QuickClipRow(item: item, isSelected: true, compact: true, pickNumber: 1).modelContainer(db))
        #expect(regular.pixelsHigh == 54)
        #expect(compact.pixelsHigh == 47)
    }
}
