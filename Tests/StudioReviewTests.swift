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
                       showCommandPalette: .constant(false), editor: MainClipEditor(), onCommand: { _ in })
    }

    private func bitmap(_ content: some View) throws -> Data {
        let host = NSHostingView(rootView: content.frame(width: 460, height: 540))
        host.frame = NSRect(x: 0, y: 0, width: 460, height: 540)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    @Test("空格放大文字只展示正文，自动标题不应再次绘制")
    func textZoomShowsBodyOnce() async throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        for type: ClipContentType in [.text, .code, .link, .mixed] {
            let item = ClipItem(content: "A title taken from the first line\nWith more lines", contentType: type)
            item.linkTitle = "Offline fixture"
            db.mainContext.insert(item)
            func snapshot() throws -> Data {
                try bitmap(QuickPreviewPane(item: item, presentation: .zoom).modelContainer(db))
            }
            let automatic = try snapshot()
            item.displayTitle = "SECOND LINE MUST NOT APPEAR"
            let changed = try snapshot()
            #expect(automatic == changed, "Zoom caption for \(type)")
        }
        await Task.yield()
        withExtendedLifetime(db) {}
    }

    @Test("右侧与空格预览都显示短信原文、站点图标和图片 OCR")
    func previewHasRichContent() async throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let prefs = try #require(UserDefaults(suiteName: UUID().uuidString))
        prefs.register(defaults: ["offlineModeEnabled": true, "webPreviewEnabled": false, OCRTaskCoordinator.enableOCRKey: true])
        let art = NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
            NSColor.orange.setFill()
            rect.fill()
            return true
        }
        let data = try #require(art.tiffRepresentation)
        let sms = ClipItem(content: "1234")
        sms.smsMessageText = "Example A"
        let link = ClipItem(content: "https://example.invalid/demo", contentType: .link)
        link.linkTitle = "Example"
        let image = ClipItem(content: "[Image]", contentType: .image, imageData: data)
        for item in [sms, link, image] { db.mainContext.insert(item) }
        for enlarged in [true, false] {
            func snapshot(_ item: ClipItem) throws -> Data {
                try bitmap(QuickPreviewPane(item: item, presentation: enlarged ? .zoom : .inline).modelContainer(db).defaultAppStorage(prefs))
            }
            sms.smsMessageText = "Example A"
            let beforeSMS = try snapshot(sms)
            sms.smsMessageText = "Example B"
            let afterSMS = try snapshot(sms)
            #expect(beforeSMS != afterSMS, "SMS enlarged=\(enlarged)")
            link.faviconData = nil
            let beforeLink = try snapshot(link)
            link.faviconData = data
            let afterLink = try snapshot(link)
            #expect(beforeLink != afterLink, "Link enlarged=\(enlarged)")
            image.ocrText = nil
            let beforeOCR = try snapshot(image)
            image.ocrText = "Example OCR"
            let afterOCR = try snapshot(image)
            #expect(beforeOCR != afterOCR, "Image OCR enlarged=\(enlarged)")
        }
        await Task.yield()
        withExtendedLifetime(db) {}
    }

    @Test("文字放大卡片按内容收高，敏感文字和搜索结果不铺满面板")
    func textZoomSize() throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        defer { withExtendedLifetime(db) {} }
        func measure(_ value: String, sensitive: Bool, search: String = "", rich: Bool = false, width: CGFloat = 640, hidden: Bool = false) -> CGSize {
            let item = ClipItem(content: value, contentType: .text)
            db.mainContext.insert(item)
            item.isSensitive = sensitive
            if rich { item.richTextType = "rtf" }
            let reveal = PreviewReveal()
            if sensitive && !hidden { reveal.itemID = item.itemID }
            let overlay = ClipZoomOverlay(item: item, previewReveal: reveal, searchText: search, closeZoom: {})
            return NSHostingController(rootView: overlay.card.modelContainer(db))
                .sizeThatFits(in: CGSize(width: width, height: 530))
        }
        let lines = (1...8).map { "第\($0)行 文字预览" }.joined(separator: "\n")
        for sensitive in [false, true] {
            let short = measure("Example", sensitive: sensitive, rich: true)
            let medium = measure(lines, sensitive: sensitive, search: "文字")
            let long = measure(String(repeating: lines + "\n", count: 100), sensitive: sensitive)
            let compact = measure("Example", sensitive: sensitive)
            let wrapped = measure(lines, sensitive: sensitive, width: 195)
            #expect(compact.width < 400 && compact.width < long.width)
            #expect(wrapped.width <= 195 && wrapped.height > medium.height)
            #expect(short.height > 0 && short.height < 150)
            #expect(medium.height > short.height && medium.height < 420)
            #expect(long.height > medium.height && long.height <= 530)
        }
        #expect(measure("Example", sensitive: true, hidden: true).height < 350)
    }

    @Test("放大弹性动画不改变文档布局，长文保留可滚动区域")
    func zoomTextViewport() async throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        defer { withExtendedLifetime(db) {} }
        func scrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, scroll.documentView is NSTextView { return scroll }
            return view.subviews.lazy.compactMap { scrollView($0) }.first
        }
        func entrance(_ view: NSView) -> CAKeyframeAnimation? {
            if let motion = view.layer?.animation(forKey: "previewZoom") as? CAKeyframeAnimation { return motion }
            return view.subviews.lazy.compactMap { entrance($0) }.first
        }
        let paragraph = "示例段落：中英文混排 SwiftUI 排版，包含标点与换行。"
        let window = NSPanel(contentRect: CGRect(x: -15000, y: -15000, width: 664, height: 700),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.close() }
        for enabled in [true, false] {
            let host = NSHostingView(rootView: PanelZoomEntrance(enabled: enabled) {
                Color.clear.frame(width: 664, height: 700)
            })
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            #expect((entrance(host) != nil) == enabled)
        }
        for count in [6, 8, 12, 100] {
            let text = String(repeating: paragraph + "\n", count: count)
            let item = ClipItem(content: text, contentType: .text)
            db.mainContext.insert(item)
            if count == 12 {
                let rich = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 21)])
                item.richTextType = "rtf"
                item.richTextData = rich.rtf(from: NSRange(location: 0, length: rich.length))
            }
            item.isSensitive = count == 8
            let reveal = QuickLookHelper.shared.zoomReveal(for: item, from: PreviewReveal())
            let overlay = ClipZoomOverlay(item: item, previewReveal: reveal, searchText: "示例", closeZoom: {})
            let host = NSHostingView(rootView: overlay.modelContainer(db).frame(width: 664, height: 700))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                #expect(entrance(host) == nil)
            } else {
                let animation = try #require(entrance(host))
                let poses = try #require(animation.values as? [NSValue])
                #expect(poses.map { $0.caTransform3DValue.m11 } == [0.92, 1.01, 1])
                #expect(animation.duration == 0.24)
            }
            try await Task.sleep(for: .milliseconds(450))
            host.layoutSubtreeIfNeeded()
            let scroll = try #require(scrollView(host))
            let view = try #require(scroll.documentView as? NSTextView)
            let layout = try #require(view.textLayoutManager)
            layout.ensureLayout(for: layout.documentRange)
            host.layoutSubtreeIfNeeded()
            let viewport = scroll.contentSize.height
            let bottom = layout.usageBoundsForTextContainer.maxY + view.textContainerInset.height
            if count == 12 {
                // 确认已经换成异步解码的富文本，不能只量首帧纯文本。
                let font = view.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
                #expect(font?.pointSize == 21)
            }
            if count < 100 {
                #expect(bottom <= viewport)
                #expect(view.frame.height <= viewport)
                #expect(scroll.verticalScroller?.isHidden == true)
            } else {
                #expect(bottom > viewport)
                #expect(viewport >= 620)
                #expect(view.textContainerInset.width >= 10)
                view.scrollToEndOfDocument(nil)
                #expect(view.visibleRect.maxY >= bottom)
            }
        }
    }

    @Test("文件、号码、颜色放大层随内容收高，避免整张空白卡片")
    func intrinsicZoom() async throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        for (type,value) in [(ClipContentType.file, "/tmp/Fixture.txt"), (.phone, "1234567"), (.color, "#448877")] {
            let item = ClipItem(content: value, contentType: type)
            db.mainContext.insert(item)
            let view = QuickPreviewPane(item: item, presentation: .zoom).modelContainer(db)
            let controller = NSHostingController(rootView: view)
            let size = controller.sizeThatFits(in: CGSize(width: 460, height: 530))
            #expect(size.height > 80 && size.height < 530, "Zoom \(type) unexpectedly measured \(size)")
        }
        await Task.yield()
        withExtendedLifetime(db) {}
    }

    @Test("窄窗完整摆下八位验证码和带分隔符的验证码")
    func narrowMessage() {
        _ = NSApplication.shared
        for code in ["12345678", "RKJ-YP6"] {
            let view = SMSCodePreview(code: code, message: "Example", fitsContent: true)
            let controller = NSHostingController(rootView: view)
            let size = controller.sizeThatFits(in: CGSize(width: 240, height: 360))
            #expect(size.width <= 240, "\(code), actual = \(size)")
        }
    }

    @Test("多图属性取整批文件，不能把首张缩略图当作唯一原件")
    func fileBatch() throws {
        let item = ClipItem(content: "/tmp/first.png\n/tmp/second.png", contentType: .image)
        item.imageData = Data([1,2,3])
        #expect(ClipPropertiesView(item: item).fileStatsContent == item.content)
        let mixed = ClipItem(content: "[Mixed]", contentType: .mixed, filePaths: "/tmp/A\n/tmp/B")
        #expect(ClipPropertiesView(item: mixed).fileStatsContent == mixed.filePaths)
        let screenshot = ClipItem(content: "[Image]", contentType: .image)
        #expect(ClipPropertiesView(item: screenshot).fileStatsContent == nil)
    }

    @Test("只含附件的混合记录展示实际文件名，三个预览入口不显示占位符")
    func mixedFiles() async throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "[Image]", contentType: .mixed)
        db.mainContext.insert(item)
        for presentation in [QuickPreviewPane.Presentation.inline, .zoom, .mainContent] {
            func snapshot() throws -> Data {
                try bitmap(QuickPreviewPane(item: item, presentation: presentation).modelContainer(db))
            }
            item.filePaths = "/tmp/first.txt\n/tmp/report-1.pdf"
            let first = try snapshot()
            item.filePaths = "/tmp/first.txt\n/tmp/report-2.pdf"
            let second = try snapshot()
            #expect(first != second, "Mixed attachments: \(presentation)")
        }
        await Task.yield()
        withExtendedLifetime(db) {}
    }

    @Test("主窗混合与邮件记录、带路径的文本有可见内容，链接使用和右栏一致的站点卡片")
    func mainPreviewContent() async throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let prefs = try #require(UserDefaults(suiteName: UUID().uuidString))
        prefs.register(defaults: ["offlineModeEnabled": true, "webPreviewEnabled": false])
        for kind: ClipContentType in [.email, .mixed] {
            let item = ClipItem(content: "text@example.invalid", contentType: kind)
            db.mainContext.insert(item)
            let first = try bitmap(detail(item).modelContainer(db))
            item.content = "next@example.invalid"
            let next = try bitmap(detail(item).modelContainer(db))
            #expect(first != next, "Visible text: \(kind)")
        }
        let link = ClipItem(content: "https://example.invalid/demo", contentType: .link)
        link.linkTitle = "Example"
        db.mainContext.insert(link)
        let a = try bitmap(detail(link).defaultAppStorage(prefs).modelContainer(db))
        let art = NSImage(size: NSSize(width: 48, height: 48), flipped: false) { rect in
            NSColor.orange.setFill()
            rect.fill()
            return true
        }
        let icon = try #require(art.tiffRepresentation)
        link.faviconData = icon
        let b = try bitmap(detail(link).defaultAppStorage(prefs).modelContainer(db))
        #expect(a != b)
        await Task.yield()
        withExtendedLifetime(db) {}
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
                           showCommandPalette: Binding(get: { opened }, set: { opened = $0 }), editor: MainClipEditor(), onCommand: { _ in })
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
