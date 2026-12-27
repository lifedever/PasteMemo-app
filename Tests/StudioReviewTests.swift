import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import PasteMemo

@Suite("Studio review regressions")
@MainActor
struct StudioReviewTests {
    @Test("Selection state drives the next plain tap for all click preferences")
    func pickThenTap() {
        let ids = (1...4).map { ClipItem(content: "\($0)", contentType: .text).persistentModelID }
        for single in [true, false] {
            for start in ["space", "command", "shift", "toolbar"] {
                var state = PanelSelection()
                state.select(ids[0])
                switch start {
                case "space": state.space(order: ids)
                case "toolbar": state.toolbar(order: ids)
                default:
                    _ = state.tap(ids[1], flags: start == "command" ? .command : .shift,
                                  single: single, time: 1, count: 1, order: ids)
                }
                let before = state.ids
                #expect(before.contains(ids[0]))
                #expect(state.tap(ids[2], flags: [], single: single, time: 2, count: 1, order: ids) == .toggle)
                #expect(state.ids == before.union([ids[2]]))
                #expect(state.tap(ids[2], flags: [], single: single, time: 2.05, count: 2, order: ids) == .toggle)
                #expect(state.ids == before)
                #expect(state.tap(ids[3], flags: .control, single: single, time: 3, count: 1, order: ids) == .ignore)
                state.select(ids[0])
                let normal = state.tap(ids[1], flags: [], single: single, time: 4, count: 1, order: ids)
                #expect(normal == (single ? .paste(respectAutoPaste: false) : .select))
            }
        }
    }

    @Test("A double click that clears the last checkbox cannot paste on mouse-up two")
    func lastCheck() {
        let id = ClipItem(content: "row", contentType: .text).persistentModelID
        var state = PanelSelection()
        state.select(id)
        state.space(order: [id])
        #expect(state.tap(id, flags: [], single: true, time: 1, count: 1, order: [id]) == .toggle)
        #expect(!state.isPicking)
        #expect(state.tap(id, flags: [], single: true, time: 1.1, count: 2, order: [id]) == .ignore)
        #expect(state.tap(id, flags: [], single: true, time: 2, count: 1, order: [id]) == .paste(respectAutoPaste: false))
    }

    @Test("Writing hidden tabs round-trips the pinned switch independently of sorting")
    func hiddenTabs() {
        var storage = "image,code"
        let binding = Binding<String>(get: { storage }, set: { storage = $0 })
        let pinned = QuickPanelPane.tabVisibility(.pinned, storage: binding)
        pinned.wrappedValue = false
        #expect(QuickPanelSettings.hiddenTabIDs(from: storage) == ["pinned", "image", "code"])
        QuickPanelPane.tabVisibility(.type(.image), storage: binding).wrappedValue = true
        #expect(!pinned.wrappedValue)
        pinned.wrappedValue = true
        #expect(storage == "code")
        #expect(!QuickPanelSettings.defaultTabOrderIDs.contains("pinned"))
    }

    private func detail(_ item: ClipItem) -> ClipDetailView {
        ClipDetailView(item: item, clipboardManager: .shared,
                       showCommandPalette: .constant(false), onPinChange: {})
    }

    private func bitmap(_ content: some View) throws -> Data {
        let host = NSHostingView(rootView: content.frame(width: 460, height: 540))
        host.frame = NSRect(x: 0, y: 0, width: 460, height: 540)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test("Hidden preview pixels are independent of OCR, link details and paths")
    func privateDetails() throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let now = Date()
        for kind: ClipContentType in [.link, .file, .image] {
            func make(_ token: String) -> ClipItem {
                let content = kind == .link ? "https://\(token).invalid/\(token)" : "/\(token)/\(token).txt"
                let item = ClipItem(content: content, contentType: kind, createdAt: now, lastUsedAt: now)
                item.isSensitive = true
                item.displayTitle = token
                item.linkTitle = token
                item.ocrText = token
                db.mainContext.insert(item)
                return item
            }
            let a = make("alpha"), b = make("bravo")
            let main = try bitmap(detail(a).modelContainer(db))
            let other = try bitmap(detail(b).modelContainer(db))
            #expect(main == other, "Main \(kind)")
            let quick = try bitmap(QuickPreviewPane(item: a).modelContainer(db))
            let next = try bitmap(QuickPreviewPane(item: b).modelContainer(db))
            #expect(quick == next, "Quick \(kind)")
        }
    }

    @Test("Focused image grid must not disclose a sensitive title")
    func grid() throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "[Image]", contentType: .image)
        let pixels = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let png: Data = try #require(pixels.representation(using: .png, properties: [:]))
        item.imageData = png
        item.isSensitive = true
        #expect(ImageAspectCache.gridAspect(for: item) == 1)
        db.mainContext.insert(item)
        func cell(_ title: String) throws -> Data {
            item.displayTitle = title
            return try bitmap(QuickImageGridView(items: [item], pointer: nil, focusFromHover: false,
                columnCount: 1, columnWidth: 260, selectedItemIDs: [], focusedItemID: item.persistentModelID,
                showCommandPalette: false, onTap: { _ in }, onCommandPaletteDismiss: {},
                onLoadMore: {}, contextMenu: { _ in [] }, commandPalette: { _ in EmptyView() }).modelContainer(db))
        }
        let first = try cell("confidential")
        let second = try cell("different")
        #expect(first == second)
        item.isSensitive = false
        #expect(ImageAspectCache.gridAspect(for: item) == 2)
        let visible = try cell("public")
        #expect(first != visible)
    }

    @Test("Main window dispatches clicks to the toolbar in all three layouts",
          arguments: [1120, 1024, 800])
    func detailToolbarClick(width: Int) throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "Example", contentType: .code)
        db.mainContext.insert(item)
        var opened = false
        let previousLanguage = LanguageManager.shared.current
        LanguageManager.shared.current = "zh-Hans"
        defer { LanguageManager.shared.current = previousLanguage }
        let size = NSSize(width: width, height: 500)
        let root = HSplitView {
            Color.clear.frame(width: 191)
            Color.clear.frame(width: 318)
            ClipDetailView(item: item, clipboardManager: .shared,
                           showCommandPalette: Binding(get: { opened }, set: { opened = $0 }), onPinChange: {})
                .modelContainer(db)
                .frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity).layoutPriority(1)
                .ignoresSafeArea(.container, edges: .top)
        }
        let controller = SettingsRoot.controller(size: size, rootView: root)
        let window = CallbackWindow(contentRect: .init(origin: .zero, size: size),
                                    styleMask: SettingsRoot.windowStyle, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentViewController = controller
        window.setContentSize(size)
        MainWindowView.configure(window)
        window.alphaValue = 0
        window.setFrameOrigin(CGPoint(x: -12000, y: -12000))
        window.orderBack(nil)
        defer { window.close() }
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let frame = try #require(controller.view.superview)
        // Button centers in the Chinese layout, in window coordinates.
        // Wide shows both labels, default only Copy, minimum uses two rows.
        let moreX: CGFloat = switch width {
        case 1120: 868
        case 1024: 854
        default: 762
        }
        let more = NSPoint(x: moreX, y: size.height - 30)
        let edit = width == 800 ? NSPoint(x: 582, y: size.height - 77)
                                : NSPoint(x: moreX - 3 * 33, y: more.y)

        func click(_ point: NSPoint) throws {
            let target = try #require(frame.hitTest(point))
            try #require(target.isDescendant(of: controller.view))
            try #require(!(target is DraggableView))
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        if width == 1120 {
            #expect(frame.hitTest(NSPoint(x: 601, y: more.y)) is DraggableView)
        }
        try click(more)
        try #require(opened)
        try click(more)
        #expect(!opened)
        func containsEditor(_ view: NSView) -> Bool {
            if let text = view as? NSTextView, text.isEditable { return true }
            return view.subviews.contains(where: containsEditor)
        }
        #expect(!containsEditor(controller.view))
        try click(edit)
        #expect(containsEditor(controller.view))
    }

    @Test("Detail copy action stays in the header at default and minimum column widths")
    func detailActionsAtTop() throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "Example", contentType: .text)
        db.mainContext.insert(item)
        for width: CGFloat in [513, 270] {
            item.isSensitive = width == 270
            let content = detail(item)
                .modelContainer(db).environment(\.studioAccent, .blue)
                .environment(\.colorScheme, .light)
                .frame(width: width, height: 500)
            let host = NSHostingView(rootView: content)
            host.frame = NSRect(x: 0, y: 0, width: width, height: 500)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            // Look for the broad blue fill of the copy capsule, not its translated label.
            func hasCopyButton(in range: Range<Int>) -> Bool {
                let scale = CGFloat(rep.pixelsWide) / width
                for y in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
                    var hits = 0
                    for x in stride(from: Int(width) - 100, to: Int(width), by: 2) {
                        if let color = rep.colorAt(x: Int(CGFloat(x) * scale), y: Int(CGFloat(y) * scale))?.usingColorSpace(.sRGB),
                           color.blueComponent > 0.76, color.redComponent < 0.35 { hits += 1 }
                    }
                    if hits >= 11 { return true }
                }
                return false
            }
            #expect(hasCopyButton(in: 0..<(width == 513 ? 61 : 106)))
            #expect(!hasCopyButton(in: 420..<500))
        }
    }

    @Test("Main controls share the traffic light row, without a second title bar")
    func mainHeader() async throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let size = MainWindowView.defaultSize
        let root = MainWindowView().environmentObject(ClipboardManager.shared).modelContainer(db)
        let controller = SettingsRoot.controller(size: size, rootView: root)
        let window = CallbackWindow(contentRect: .init(origin: .zero, size: size),
                                    styleMask: SettingsRoot.windowStyle, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = controller
        window.setContentSize(size)
        MainWindowView.configure(window)
        controller.view.layoutSubtreeIfNeeded()
        await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
        controller.view.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let views = descendants(controller.view)
        let headers = views.compactMap { $0 as? DraggableView }
        try #require(headers.count == 3)
        let split = try #require(views.first { $0 is NSSplitView })
        for header in headers {
            let rect = header.convert(header.bounds, to: split)
            #expect(abs(split.isFlipped ? rect.minY : split.bounds.height - rect.maxY) <= 1)
            #expect(abs(rect.height - 61) < 1)
        }
        let field = try #require(views.first { $0 is NSTextField })
        let fieldY = field.convert(field.bounds, to: split).midY
        #expect((split.isFlipped ? fieldY : split.bounds.height - fieldY) < 40)
    }

    @Test("A small saved main window cannot collapse the three columns")
    func savedMainSize() {
        _ = NSApplication.shared
        let name = UUID().uuidString
        defer { NSWindow.removeFrame(usingName: name) }
        let window = CallbackWindow(contentRect: NSRect(x: 100, y: 200, width: 560, height: 365),
                                    styleMask: SettingsRoot.windowStyle, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.saveFrame(usingName: name)
        MainWindowView.configure(window)
        window.setContentSize(MainWindowView.defaultSize)
        window.restoreUserFrame(named: name)
        #expect(window.frame.size == NSSize(width: 800, height: 500))
    }

    @Test("Saved sidebar and history widths survive rebuilding the split")
    func columns() async throws {
        _ = NSApplication.shared
        let domain = "StudioColumns-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        func open() async throws -> (NSWindow, NSSplitView) {
            let root = HSplitView {
                Color.clear.frame(minWidth: 160, idealWidth: 191, maxWidth: 220)
                Color.clear.frame(minWidth: 250, idealWidth: 318, maxWidth: 450)
                    .background(MainSplitSizing(defaults: defaults))
                Color.clear.frame(minWidth: 270, maxWidth: .infinity).layoutPriority(1)
            }
            let controller = SettingsRoot.controller(size: MainWindowView.defaultSize, rootView: root)
            let window = CallbackWindow(contentRect: .init(origin: .zero, size: MainWindowView.defaultSize),
                                  styleMask: SettingsRoot.windowStyle, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = controller
            MainWindowView.configure(window)
            controller.view.layoutSubtreeIfNeeded()
            await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
            controller.view.layoutSubtreeIfNeeded()
            func find(_ view: NSView) -> NSSplitView? {
                if let split = view as? NSSplitView { return split }
                return view.subviews.lazy.compactMap { find($0) }.first
            }
            return (window, try #require(find(controller.view)))
        }
        let (window, split) = try await open()
        #expect(window.contentMinSize == NSSize(width: 800, height: 500))
        let key = "MainManagerWindow.columnWidths"
        defaults.set(["sidebar": 220, "history": 450], forKey: key)
        split.setPosition(204, ofDividerAt: 0)
        split.setPosition(562, ofDividerAt: 1)
        split.layoutSubtreeIfNeeded()
        func archive() -> [String: CGFloat] { defaults.dictionary(forKey: key) as? [String: CGFloat] ?? [:] }
        #expect(archive() == ["sidebar": 220, "history": 450])
        window.setContentSize(MainWindowView.minimumSize)
        split.layoutSubtreeIfNeeded()
        split.setPosition(495, ofDividerAt: 1)
        split.layoutSubtreeIfNeeded()
        #expect(archive() == ["sidebar": 220, "history": 450])
        window.setContentSize(MainWindowView.defaultSize)
        split.layoutSubtreeIfNeeded()
        func drag(_ index: Int, delta: CGFloat) throws {
            let column = split.arrangedSubviews[index]
            let edge = column.frame.maxX + split.dividerThickness / 2
            let point = split.convert(NSPoint(x: edge, y: split.bounds.midY), to: nil)
            let before = archive()
            let width = column.frame.width
            func send(_ type: NSEvent.EventType, _ offset: CGFloat) throws {
                let event = try #require(NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x + offset, y: point.y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try send(.leftMouseDown, 0)
            try send(.leftMouseDragged, delta / 2)
            try send(.leftMouseDragged, delta)
            #expect(archive() == before)
            try send(.leftMouseUp, delta)
            split.layoutSubtreeIfNeeded()
            #expect(column.frame.width != width)
            #expect(archive()[index == 0 ? "sidebar" : "history"] == column.frame.width)
        }
        window.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        window.orderBack(nil)
        window.displayIfNeeded()
        try drag(0, delta: split.arrangedSubviews[0].frame.width > 190 ? -14 : 14)
        #expect(archive()["history"] == 450)
        try drag(1, delta: split.arrangedSubviews[1].frame.width > 400 ? -28 : 28)
        let widths = split.arrangedSubviews.prefix(2).map { $0.frame.width }
        #expect(archive() == ["sidebar": widths[0], "history": widths[1]])
        window.close()
        let (other, restored) = try await open()
        defer { other.close() }
        let actual = restored.arrangedSubviews.prefix(2).map { $0.frame.width }
        #expect(actual == widths)
    }

    @Test("Legacy shelf selector fits the 34 pt header even at narrow widths")
    func legacyShelf() {
        _ = NSApplication.shared
        let tabs = LegacyPanelTabs(filterItems: [(filter: 0, label: "Everything"), (filter: 1, label: "Pinned"),
                                                (filter: 2, label: "Photographs and illustrations")],
                                   selectedFilter: .constant(2), isShelf: true)
        let view = NSHostingView(rootView: tabs.frame(width: 112))
        let size = view.fittingSize
        #expect(size.height <= 34)
        #expect(size.width == 112)
    }
}
