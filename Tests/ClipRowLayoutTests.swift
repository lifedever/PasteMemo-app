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

    @Test func rowSpacing() throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "Example", contentType: .text)
        db.mainContext.insert(item)
        let regular = try render(QuickClipRow(item: item, isSelected: false).modelContainer(db))
        let compact = try render(QuickClipRow(item: item, isSelected: true, compact: true, pickNumber: 1).modelContainer(db))
        #expect(regular.pixelsHigh == 60)
        #expect(compact.pixelsHigh == 44)
    }
}
