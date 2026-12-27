import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import PasteMemo

@Suite("Quick panel mouse interaction", .serialized)
@MainActor
struct QuickPanelPointerTests {
    @Test("默认单击选中，同一条双击沿用回车设置；打开开关后单击直接粘贴")
    func clickModes() {
        let a = ClipItem(content: "A", contentType: .text).persistentModelID
        let b = ClipItem(content: "B", contentType: .text).persistentModelID
        var clicks = QuickPanelClicks()
        #expect(clicks.action(for: a, singleClick: false, flags: [], time: 1, clickCount: 1) == .select)
        #expect(clicks.action(for: b, singleClick: false, flags: [], time: 1.1, clickCount: 1) == .select)
        #expect(clicks.action(for: b, singleClick: false, flags: [], time: 1.2, clickCount: 2) == .paste(respectAutoPaste: true))
        #expect(clicks.action(for: a, singleClick: true, flags: [], time: 2, clickCount: 1) == .paste(respectAutoPaste: false))
        #expect(clicks.action(for: a, singleClick: true, flags: [], time: 2.1, clickCount: 2) == .ignore)
        #expect(clicks.action(for: b, singleClick: true, flags: [], time: 2.2, clickCount: 1) == .paste(respectAutoPaste: false))
    }

    @Test("修饰键不粘贴，连续点选也不能误判为双击", arguments: [false, true])
    func modifiedClicks(single: Bool) {
        let id = ClipItem(content: "A", contentType: .text).persistentModelID
        var clicks = QuickPanelClicks()
        _ = clicks.action(for: id, singleClick: single, flags: [], time: 1, clickCount: 1)
        #expect(clicks.action(for: id, singleClick: single, flags: .command, time: 1.1, clickCount: 2) == .toggle)
        #expect(clicks.action(for: id, singleClick: single, flags: .shift, time: 1.2, clickCount: 1) == .extend)
        #expect(clicks.action(for: id, singleClick: single, flags: .control, time: 1.3, clickCount: 1) == .ignore)
    }

    @Test("多选、挑选、按下鼠标或修饰键时不跟随，按住 Option 仍可预览")
    func hoverGates() {
        func allowed(_ flags: NSEvent.ModifierFlags = [], multi: Bool = false, picking: Bool = false, buttons: Int = 0) -> Bool {
            QuickPanelPointer.allowsHover(multiSelected: multi, picking: picking, flags: flags, pressedButtons: buttons)
        }
        #expect(allowed())
        #expect(allowed(.option))
        #expect(!allowed(.command))
        #expect(!allowed(.shift))
        #expect(!allowed(.control))
        #expect(!allowed(multi: true))
        #expect(!allowed(picking: true))
        #expect(!allowed(buttons: 1))
        #expect(!allowed(buttons: 2))
    }

    enum Layout: CaseIterable { case list, compact, grid, shelf }

    @Test("Releasing the modifier before mouse-up must not paste", arguments: Layout.allCases)
    func earlyRelease(_ layout: Layout) throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let items = (0..<2).map { ClipItem(content: "row-\($0)", contentType: layout == .grid ? .image : .text) }
        items.forEach(db.mainContext.insert)
        try db.mainContext.save()
        let ids = items.map(\.persistentModelID)
        let window = KeyablePanel(contentRect: NSRect(x: -10000, y: -10000, width: 420, height: 210),
                                  styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        window.refuseKey = true
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var picks = PanelSelection()
        var actions: [QuickPanelClicks.Action] = []
        let content = panel(layout, items: items, pointer: QuickPanelPointer()) { [unowned window] id in
            actions.append(picks.tap(id, flags: window.takeClickModifiers(),
                                     single: true, time: 1, count: 1, order: ids))
        }
        let host = NSHostingView(rootView: content.modelContainer(db))
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        for modifier: NSEvent.ModifierFlags in [.command, .shift, []] {
            picks = PanelSelection()
            picks.select(ids[0])
            actions.removeAll()
            let point = layout == .grid || layout == .shelf ? NSPoint(x: 265, y: 155) : NSPoint(x: 90, y: 110)
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point,
                    modifierFlags: type == .leftMouseDown ? modifier : [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            let expected: QuickPanelClicks.Action = modifier == .command ? .toggle :
                (modifier == .shift ? .extend : .paste(respectAutoPaste: false))
            #expect(actions == [expected])
            #expect(picks.ids == (modifier.isEmpty ? [ids[1]] : Set(ids)))
        }
    }

    /// 挂载真实行和卡片，窗口始终离屏。坐标用窗口内的点，不操作系统指针和剪贴板。
    @Test("四种布局都只跟随真实移动，离开条目保留预览", arguments: Layout.allCases)
    func hoverInPanel(_ layout: Layout) throws {
        let pointer = QuickPanelPointer()
        let container = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let items = (0..<2).map { ClipItem(content: "clip-\($0)", contentType: layout == .grid ? .image : .text) }
        items.forEach(container.mainContext.insert)
        try container.mainContext.save()
        let window = makeWindow(content: panel(layout, items: items, pointer: pointer).modelContainer(container))
        defer { pointer.stop(); window.close() }
        var seen: [PersistentIdentifier] = []
        pointer.start(in: window) { seen.append($0) }
        let horizontal = layout == .shelf || layout == .grid
        let first = window.convertPoint(toScreen: CGPoint(x: 90, y: 155))
        let second = window.convertPoint(toScreen: horizontal ? CGPoint(x: 265, y: 155) : CGPoint(x: 90, y: 110))
        pointer.reset(at: first)
        pointer.moved(to: first)
        #expect(seen.isEmpty)
        pointer.moved(to: second)
        if layout == .grid { pointer.moved(to: window.convertPoint(toScreen: CGPoint(x: 210, y: 155))) }
        if layout == .shelf {
            let gap = 16 + 14 + ShelfCardMetrics.spacing * 1.5 + ShelfCardMetrics.width(for: items[0])
            pointer.moved(to: window.convertPoint(toScreen: CGPoint(x: gap, y: 155)))
            #expect(seen == [items[1].persistentModelID])
        }
        pointer.moved(to: first)
        pointer.moved(to: window.convertPoint(toScreen: CGPoint(x: -10, y: 0)))
        #expect(seen == [items[1].persistentModelID, items[0].persistentModelID])
    }

    @Test("滚轮停下按新位置预览一次，按键、惯性尾帧和关闭不夺回焦点")
    func scrollAndKeyboard() async throws {
        let pointer = QuickPanelPointer()
        let a = ClipItem(content: "A", contentType: .text).persistentModelID
        let b = ClipItem(content: "B", contentType: .text).persistentModelID
        let window = makeWindow(content: Color.clear.quickPanelHover(a, pointer: pointer))
        defer { pointer.stop(); window.close() }
        var seen: [PersistentIdentifier] = []
        pointer.start(in: window) { seen.append($0) }
        let point = window.convertPoint(toScreen: CGPoint(x: 80, y: 90))
        pointer.scrolled(momentum: false, at: point)
        pointer.scrolled(momentum: true, at: point)
        // 滚动后同一个点下已经是另一条记录。
        let host = NSHostingView(rootView: Color.clear.quickPanelHover(b, pointer: pointer))
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(seen.isEmpty)
        try await Task.sleep(for: .milliseconds(180))
        #expect(seen == [b])
        pointer.scrolled(momentum: false, at: point)
        pointer.reset(at: point)
        pointer.moved(to: point)
        pointer.scrolled(momentum: true, at: point)
        try await Task.sleep(for: .milliseconds(150))
        #expect(seen == [b])
        pointer.scrolled(momentum: false, at: point)
        pointer.stop()
        try await Task.sleep(for: .milliseconds(150))
        #expect(seen == [b])
    }

    private func makeWindow(content: some View) -> NSWindow {
        _ = NSApplication.shared
        let frame = CGRect(x: -10000, y: -10000, width: 420, height: 210)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return window
    }

    @ViewBuilder
    private func panel(_ layout: Layout, items: [ClipItem], pointer: QuickPanelPointer,
                       tap: @escaping (PersistentIdentifier) -> Void = { _ in }) -> some View {
        let groups = [GroupedItem(group: .today, items: items)]
        switch layout {
        case .list, .compact:
            let compact = layout == .compact
            let rows = ClipHistoryListBuilder.makeRows(from: groups)
            NativeClipHistoryList(
                rows: rows, rowIndexByItemID: ClipHistoryListBuilder.rowIndexByItemID(rows: rows),
                itemsByID: Dictionary(uniqueKeysWithValues: items.map { ($0.persistentModelID, $0) }),
                canLoadMore: false, selectedItemIDs: [], focusedItemID: nil, scrollTargetID: nil,
                showCommandPalette: false, allowMultipleSelection: true, scrollAlignment: .nearest,
                itemRowHeight: QuickClipRow.rowHeight(compact: compact), headerRowHeight: QuickClipRow.headerHeight,
                onItemTap: tap, onItemRightClick: { _ in }, onCommandPaletteDismiss: {}, onLoadMore: {},
                rowContent: { item, selected in
                    QuickClipRow(item: item, isSelected: selected, compact: compact)
                        .quickPanelHover(item.persistentModelID, pointer: pointer)
                }, headerContent: { _ in EmptyView() }, contextMenu: { _ in [] }, commandPaletteContent: { _ in EmptyView() }
            )
        case .grid:
            QuickImageGridView(
                items: items, pointer: pointer, focusFromHover: true, columnCount: 2, columnWidth: 150,
                selectedItemIDs: [], focusedItemID: nil, showCommandPalette: false, onTap: tap,
                onCommandPaletteDismiss: {}, onLoadMore: {}, contextMenu: { _ in [] }, commandPalette: { _ in EmptyView() }
            )
        case .shelf:
            ShelfStripView(
                groups: groups, pointer: pointer, focusFromHover: true, focusedID: nil, selectedIDs: [],
                pickOrder: [], showsShortcutNumbers: false, shortcutIndex: { _ in nil },
                onTap: tap, onLoadMore: {}, contextMenu: { _ in [] }, dragEnabled: true,
                itemsForDrag: { _ in [] }, onDragDelivered: { _ in }, onFocusedCardFrame: { _, _ in }
            )
        }
    }
}
