import AppKit
import SwiftUI
import SwiftData
import Testing
@testable import PasteMemo

@MainActor
struct PanelSurfaceTests {
    @Test("Quick panel and main window can scroll the last record above the floating controls")
    func scrollSurface() throws {
        _ = NSApplication.shared
        let items = (1...20).map { ClipItem(content: "PasteMemo \($0)", contentType: .text) }
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        items.forEach { db.mainContext.insert($0) }
        defer { withExtendedLifetime(db) {} }
        let rows = ClipHistoryListBuilder.makeRows(from: [GroupedItem(group: .today, items: items)])
        enum Surface { case list, split, main }
        for mode in [Surface.list, .split, .main] {
            let compact = mode == .list
            let size = CGSize(width: compact ? 842 : 370, height: 470)
            let root = NativeClipHistoryList(
                rows: rows, rowIndexByItemID: ClipHistoryListBuilder.rowIndexByItemID(rows: rows),
                itemsByID: Dictionary(uniqueKeysWithValues: items.map { ($0.persistentModelID, $0) }),
                canLoadMore: false, selectedItemIDs: [], focusedItemID: nil, scrollTargetID: items.last?.persistentModelID,
                showCommandPalette: false, allowMultipleSelection: true, scrollAlignment: mode == .main ? .center : .nearest,
                itemRowHeight: QuickClipRow.rowHeight(compact: compact), headerRowHeight: QuickClipRow.headerHeight,
                onItemTap: { _ in }, onItemRightClick: { _ in }, onCommandPaletteDismiss: {}, onLoadMore: {},
                rowContent: { item, selected in QuickClipRow(item: item, isSelected: selected, compact: compact) },
                headerContent: { _ in EmptyView() }, contextMenu: { _ in [] }, commandPaletteContent: { _ in EmptyView() },
                bottomClearance: PanelChrome.clearance
            )
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -15000, y: -15000), size: size),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: .darkAqua)
            window.alphaValue = 0
            let host = NSHostingView(rootView: root)
            host.sizingOptions = []
            window.contentView = host
            window.setContentSize(size)
            window.orderBack(nil)
            defer { window.close() }
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.32))
            host.layoutSubtreeIfNeeded()
            #expect(host.bounds.size == size)
            let table = try #require(findTable(host))
            let scroll = try #require(table.enclosingScrollView)
            #expect(table.numberOfRows >= 20)
            #expect(scroll.contentInsets.bottom == PanelChrome.clearance)
            let bottom = scroll.convert(scroll.bounds, to: nil).minY
            #expect(abs(bottom) < 1)
            let last = table.rect(ofRow: table.numberOfRows - 1)
            scroll.contentView.scroll(to: CGPoint(x: 0, y: last.maxY))
            let rowFrame = table.convert(last, to: nil)
            #expect(rowFrame.minY >= 52)
        }
    }

    @Test func sensitiveMenuHidesZoomUntilRevealed() throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "Private", contentType: .text)
        db.mainContext.insert(item)
        item.isSensitive = true
        let menu = CommandPaletteContent(item: item, isMultiSelected: false, onAction: { _ in },
                                         onDismiss: {}, embedded: true)
        #expect(!menu.actions.contains(.zoom))
        item.isSensitive = false
        #expect(menu.actions.contains(.zoom))
        withExtendedLifetime(db) {}
    }

    @Test("The action menu measures its rows before attaching to the child panel")
    func menuHeight() throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "PasteMemo", contentType: .text)
        db.mainContext.insert(item)
        defer { withExtendedLifetime(db) {} }
        let menu = CommandPaletteContent(item: item, isMultiSelected: false, onAction: { _ in },
                                         onDismiss: {}, embedded: true)
        #expect(Array(menu.actions.prefix(7)) == [.paste, .copy, .zoom, .pin(isPinned: false), .addToRelay, .pick, .delete])
        #expect(menu.actions.contains(.pasteAndDestroy))
        #expect(menu.keycaps(for: .copy, digit: nil) == ["⌘", "C"])
        #expect(menu.keycaps(for: .delete, digit: nil) == ["⌘", "⌫"])
        #expect(CommandPaletteContent.rowDuration(index: 0, down: true) < CommandPaletteContent.rowDuration(index: 6, down: true))
        #expect(CommandPaletteContent.rowDuration(index: 0, down: false) > CommandPaletteContent.rowDuration(index: 6, down: false))
        let card = menu.frame(width: 272).frame(maxHeight: 390).fixedSize(horizontal: false, vertical: true)
        let probe = NSHostingView(rootView: card)
        probe.sizingOptions = [.intrinsicContentSize]
        probe.frame = CGRect(x: 0, y: 0, width: 272, height: 390)
        probe.layoutSubtreeIfNeeded()
        #expect(probe.intrinsicContentSize.height > 200)
        #expect(probe.intrinsicContentSize.height == 334)
    }

    private func findTable(_ view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
            if let table = findTable(child) { return table }
        }
        return nil
    }
}
