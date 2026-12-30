import AppKit
import SwiftUI
import SwiftData
import WebKit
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

    @Test("同一窗口放大网页再收起，右栏取回原来的网页，其他窗口不受影响")
    func webPreviewReturnsToInline() async throws {
        _ = NSApplication.shared
        let image = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 12,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try #require(image.representation(using: .png, properties: [:])).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        func makeWindow() -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: -15000, y: -15000, width: 420, height: 320),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.orderBack(nil)
            return window
        }
        func browser(in view: NSView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            for child in view.subviews {
                if let web = browser(in: child) { return web }
            }
            return nil
        }
        func mount(_ window: NSWindow, zoom: Bool = false) async throws -> NSHostingView<AnyView> {
            let root = try #require(window.contentView)
            let host = NSHostingView(rootView: AnyView(WebPreviewView(url: url, isZoom: zoom)))
            host.sizingOptions = []
            host.frame = root.bounds
            root.addSubview(host)
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            return host
        }

        let first = makeWindow(), other = makeWindow()
        defer { first.close(); other.close() }
        let sidebar = try await mount(first)
        let original = try #require(browser(in: sidebar))
        let overlay = try await mount(first, zoom: true)
        #expect(browser(in: overlay) === original)
        overlay.rootView = AnyView(EmptyView())
        overlay.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        #expect(browser(in: sidebar) === original)
        let second = try await mount(other)
        let separate = try #require(browser(in: second))
        #expect(separate !== original)
        #expect(browser(in: sidebar) === original)
    }

    @Test("多图预览说明只统计文件，不复用第一张图片尺寸")
    func multiPictureCaption() async throws {
        let item = ClipItem(content: "/tmp/first.png\n/tmp/second.png", contentType: .image, imageData: Data([1]))
        let summary = await StudioPreviewCaption(item: item).summary()
        #expect(summary == "\(L10n.tr("detail.fileCount"))  ·  2")
    }

    @Test("主窗和面板菜单首键执行操作，主动搜索后打字不执行操作，回车用当前记录，松开 Option 恢复遮罩")
    func paletteTracksUpdatedSelection() async throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let first = ClipItem(content: "https://first.example/path", contentType: .link)
        let second = ClipItem(content: "https://second.example/path", contentType: .link)
        let sensitive = ClipItem(content: "Private")
        sensitive.isSensitive = true
        for item in [first, second, sensitive] { db.mainContext.insert(item) }
        try db.mainContext.save()
        first.ocrText = "Recognized text"
        let modifiers = OptionKeyMonitor.shared
        let original = modifiers.isOptionPressed
        defer { modifiers.isOptionPressed = original }
        var used: [String] = []
        let origins: [(CommandPalettePanel.Host, Bool, Bool)] = [
            (.main, true, true), (.quick, false, false), (.quick, true, true),
            (.quick, false, true), (.quick, true, false)  // 贴边方向与按钮位置可以不同
        ]
        for (owner, toolbar, opensDown) in origins {
            var dismissals = 0
            func card(_ item: ClipItem, multiple: Bool = false) -> AnyView {
                AnyView(CommandPaletteContent(
                    item: item, isMultiSelected: multiple, selection: multiple ? [first, second] : [],
                    onAction: {
                        if case .openLink(let url, _, _) = $0 { used.append(url) }
                        else { used.append($0.label) }
                    },
                    onDismiss: { dismissals += 1 }, host: owner, toolbar: toolbar, opensDown: opensDown
                ).modelContainer(db))
            }
            let size = NSSize(width: CommandPaletteContent.cardWidth, height: CommandPaletteContent.cardHeight)
            let rect = NSRect(x: -15_100, y: -15_100, width: size.width + 2 * PaletteStage.inset,
                              height: size.height + 2 * PaletteStage.inset)
            let window = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.orderBack(nil)
            defer { window.close() }

            // 和真实菜单一样先建立窗口，再通过动画容器挂载 SwiftUI 内容。
            func install(_ item: ClipItem, multiple: Bool = false) -> NSHostingView<AnyView> {
                let host = NSHostingView(rootView: card(item, multiple: multiple))
                host.sizingOptions = []
                host.safeAreaRegions = []
                PaletteStage(content: host, size: size).installCard(in: window)
                return host
            }
            func event(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags = [], key: UInt16) throws -> NSEvent {
                let text = [35: "p", 5: "g", 15: "r", 44: "/", 3: "f", 49: " "][key] ?? ""
                return try #require(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                    timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: text,
                    charactersIgnoringModifiers: text, isARepeat: false, keyCode: key))
            }
            func send(_ type: NSEvent.EventType, flags: NSEvent.ModifierFlags = [], key: UInt16) throws {
                NSApp.sendEvent(try event(type, flags: flags, key: key))
            }
            for multiple in [false, true] {
                _ = install(first, multiple: multiple)
                try send(.keyDown, key: 15)
                #expect(used == [CommandAction.addToRelay.label])
                #expect(dismissals == 1)
                used.removeAll()
                dismissals = 0
            }
            modifiers.isOptionPressed = false
            for item in [first, sensitive] {
                _ = install(item)
                try send(.keyDown, key: 49)
                #expect(used == [CommandAction.zoom.label])
                #expect(dismissals == 1)
                used.removeAll()
                dismissals = 0
            }
            _ = install(first)
            #expect(!(window.firstResponder is NSTextView))
            try send(.keyDown, flags: .command, key: 2) // ⌘D 不能当成 D 删除
            #expect(used.isEmpty)
            try send(.keyDown, key: 5)
            #expect(used == [CommandAction.pasteOCR.label])
            #expect(dismissals == 1)
            used.removeAll()
            dismissals = 0
            let view = install(first)
            if toolbar { try await Task.sleep(for: .milliseconds(330)) }
            try send(.keyDown, key: 44)
            // 不等下一轮 RunLoop，首键必须直接进入操作搜索框。
            let field = try #require(window.firstResponder as? NSTextView)
            #expect(field.isFieldEditor && field.isEditable)
            // 离屏窗口不抢系统键盘。NSApp 测监听器，窗口直接收到首个按键，不手动插入文字。
            try send(.keyDown, key: 35)
            try send(.keyDown, key: 9)
            try send(.keyDown, key: 5)
            try send(.keyDown, key: 49)
            try send(.keyDown, key: 15)
            try send(.keyDown, flags: .command, key: 51)
            #expect(used.isEmpty)
            window.sendEvent(try event(.keyDown, key: 35))
            #expect(field.string == "p")
            try await Task.sleep(for: .milliseconds(80))
            #expect(window.firstResponder === field && field.string == "p")
            try await Task.sleep(for: .milliseconds(100))
            modifiers.isOptionPressed = false
            try send(.flagsChanged, flags: .option, key: 58)
            #expect(QuickLookHelper.shared.allowsPreview(sensitive))
            modifiers.isOptionPressed = true
            try send(.flagsChanged, key: 58)
            #expect(!QuickLookHelper.shared.allowsPreview(sensitive))

            view.rootView = card(second)
            try await Task.sleep(for: .milliseconds(100))
            #expect(window.firstResponder === field)
            #expect(field.string == "p")

            field.setMarkedText("fu", selectedRange: NSRange(location: 2, length: 0),
                                replacementRange: NSRange(location: 0, length: 1))
            #expect(field.hasMarkedText())
            view.rootView = card(second)
            try await Task.sleep(for: .milliseconds(50))
            #expect(window.firstResponder === field && field.hasMarkedText())
            try send(.keyDown, key: 36)
            #expect(used.isEmpty && dismissals == 0)
            field.insertText("复制", replacementRange: field.markedRange())
            #expect(!field.hasMarkedText())
            #expect(field.string == "复制")

            // 搜索操作名并回车执行，取换过的记录而非打开菜单时的旧记录。
            let action = try #require(TextEntityExtractor.openableLink(for: second))
            let label = CommandAction.openLink(url: action.url, display: action.display, primary: true).label
            field.insertText(label, replacementRange: NSRange(location: 0, length: field.string.utf16.count))
            try await Task.sleep(for: .milliseconds(60))
            try send(.keyDown, key: 36)
            #expect(used == [second.content])
            #expect(dismissals == 1)
            used.removeAll()

            func click(fromTop offset: CGFloat) throws {
                let point = NSPoint(x: rect.width / 2, y: rect.height - PaletteStage.inset - offset)
                for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                    let click = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    window.sendEvent(click)
                }
            }

            // 搜索框正下方直接是首项操作，单选和多选都不留条目预览行。
            for multiple in [false, true] {
                _ = install(first, multiple: multiple)
                try await Task.sleep(for: .milliseconds(330))
                try click(fromTop: 60)
                let top: CommandAction = toolbar ? .panelSettings : (owner == .main ? .copy : .paste)
                #expect(used == [top.label])
                used.removeAll()
            }

            // 鼠标单击搜索后，Esc 先回到操作列表，G 随即重新生效。
            _ = install(first)
            try click(fromTop: 25)
            try await Task.sleep(for: .milliseconds(80))
            let clicked = try #require(window.firstResponder as? NSTextView)
            window.sendEvent(try event(.keyDown, key: 5))
            #expect(clicked.string == "g")
            try send(.keyDown, key: 53)
            try await Task.sleep(for: .milliseconds(80))
            try send(.keyDown, key: 5)
            #expect(used == [CommandAction.pasteOCR.label])
            used.removeAll()

            // 重新打开不继承查询。⌘F 进入搜索，Esc 分两步退出，⌘K 直接关闭。
            for key: UInt16 in [53, 40] {
                _ = install(second)
                if key == 53 { try await Task.sleep(for: .milliseconds(330)) }
                #expect(!(window.firstResponder is NSTextView))
                try send(.keyDown, flags: .command, key: 3)
                let search = try #require(window.firstResponder as? NSTextView)
                #expect(search.isFieldEditor && search.string.isEmpty)
                window.sendEvent(try event(.keyDown, key: 35))
                #expect(search.string == "p")
                try await Task.sleep(for: .milliseconds(80))
                #expect(window.firstResponder === search && search.string == "p")
                window.sendEvent(try event(.keyDown, key: 5))
                window.sendEvent(try event(.keyDown, key: 35))
                #expect(search.string == "pgp")
                window.sendEvent(try event(.keyDown, key: 49))
                #expect(search.string == "pgp ")
                #expect(used.isEmpty)
                try send(.keyDown, key: 125)
                try send(.keyDown, key: 126)
                let previous = dismissals
                if key == 53 {
                    try send(.keyDown, key: 53)
                    try await Task.sleep(for: .milliseconds(80))
                    #expect(dismissals == previous)
                    #expect(!(window.firstResponder is NSTextView))
                }
                try send(.keyDown, flags: key == 40 ? .command : [], key: key)
                #expect(dismissals == previous + 1)
                #expect(used.isEmpty)
            }
        }
        withExtendedLifetime(db) {}
    }

    @Test("两个窗口的截图菜单不显示无法执行的路径操作，真实文件保留")
    func screenshotActions() throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        defer { withExtendedLifetime(db) {} }
        let screenshot = ClipItem(content: "[Image]", contentType: .image, imageData: Data([1,2,3]))
        let file = ClipItem(content: "/tmp/image.png", contentType: .image)
        for item in [screenshot, file] {
            db.mainContext.insert(item)
            for host in [CommandPalettePanel.Host.main, .quick] {
                let menu = CommandPaletteContent(item: item, isMultiSelected: false, onAction: { _ in },
                                                 onDismiss: {}, host: host)
                let canCopyPath = menu.actions.contains { if case .cmdEnter = $0 { return true }; return false }
                #expect(canCopyPath == (item === file))
                #expect(menu.actions.contains(.showInFinder) == (item === file))
                #expect(menu.actions.contains(.copy))
            }
        }
    }

    @Test("主窗口多选不能套用单条操作，单选只有复制且能编辑")
    func mainActionScope() throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "One", contentType: .text)
        db.mainContext.insert(item)
        defer { withExtendedLifetime(db) {} }
        let single = CommandPaletteContent(item: item, isMultiSelected: false,
                                           onAction: { _ in }, onDismiss: {})
        #expect(single.actions.first == .copy)
        #expect(!single.actions.contains(.paste))
        #expect(single.actions.contains(.edit))
        let multiple = CommandPaletteContent(item: item, isMultiSelected: true,
                                             onAction: { _ in }, onDismiss: {})
        #expect(multiple.actions.isEmpty)
    }

    @Test("主窗口多选菜单按整组选项计算置顶、敏感、合并，快捷面板仍可粘贴")
    func menuSelectionContracts() throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        defer { withExtendedLifetime(db) {} }
        let one = ClipItem(content: "First"), two = ClipItem(content: "Second")
        db.mainContext.insert(one)
        db.mainContext.insert(two)
        two.isPinned = true
        one.isSensitive = true
        for host: CommandPalettePanel.Host in [.main, .quick] {
            let menu = CommandPaletteContent(item: one, isMultiSelected: true, selection: [one, two],
                                             onAction: { _ in }, onDismiss: {}, host: host)
            #expect(menu.actions.contains(.copy))
            #expect(menu.actions.contains(.paste) == (host == .quick))
            #expect(menu.actions.contains(.pin(isPinned: true)))
            #expect(menu.actions.contains(.toggleSensitive(isSensitive: true)))
            #expect(menu.actions.contains(.merge))
            #expect(!menu.actions.contains(.edit) && !menu.actions.contains(.zoom))
            two.contentType = .file
            #expect(!menu.actions.contains(.merge))
            two.contentType = .text
        }
    }

    @Test("右键和快捷键复制保留单条富文本、多文件 URL 与跨类型的文本顺序")
    func copySelectionRepresentations() throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally(); withExtendedLifetime(db) {} }
        let text = ClipItem(content: "First", richTextData: Data("{\\rtf1 First}".utf8), richTextType: "rtf")
        let file = ClipItem(content: "/tmp/file.txt", contentType: .file)
        let more = ClipItem(content: "/tmp/a.png\n/tmp/b.png", contentType: .image)
        let raw = ClipItem(content: "[Image]", contentType: .image)
        for item in [text, file, more, raw] { db.mainContext.insert(item) }
        func copy(_ items: [ClipItem]) {
            board.clearContents()
            ClipboardManager.shared.fill(board, withSelection: items)
        }
        copy([text])
        #expect(board.data(forType: .rtf) == text.richTextData)
        #expect(board.string(forType: .string) == "First")
        copy([file, more])
        let urls = try #require(board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
        #expect(urls.map(\.path) == ["/tmp/file.txt", "/tmp/a.png", "/tmp/b.png"])
        copy([file, text])
        #expect(board.string(forType: .string) == "/tmp/file.txt\nFirst")
        copy([file, raw])
        #expect(!((board.types ?? []).contains(.fileURL)))
    }

    @Test("右键和 ⌘K 只列出对整个选择可用的手动规则")
    func manualSelectionRules() {
        let text = ClipItem(content: "one"), other = ClipItem(content: "two")
        let scoped = AutomationRule(name: "scoped", triggerMode: .manual, conditions: [.isPinned], actions: [.pin])
        text.isPinned = true
        #expect(scoped.canRunManually(on: [text]))
        #expect(!scoped.canRunManually(on: [text, other]))
        other.isPinned = true
        #expect(scoped.canRunManually(on: [text, other]))
        let asyncRule = AutomationRule(name: "async", triggerMode: .manual, actions: [.aiTransform(prompt: "sample")])
        #expect(asyncRule.canRunManually(on: [text]))
        #expect(!asyncRule.canRunManually(on: [text, other]))
        let target = AutomationRule(name: "target", triggerMode: .manual,
                                    conditions: [.targetApp(bundleIDs: ["test.target"])], actions: [.pin])
        #expect(!target.canRunManually(on: [text]))
        #expect(target.canRunManually(on: [text], targetAppBundleID: "test.target"))
        target.triggerMode = .automatic
        #expect(!target.canRunManually(on: [text], targetAppBundleID: "test.target"))
    }

    @Test("主窗编辑命令保留进行中的修改，取消后清空，图片不进入编辑")
    func sharedMainEditor() throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        defer { withExtendedLifetime(db) {} }
        let editor = MainClipEditor()
        let item = ClipItem(content: "Sample", contentType: .text)
        db.mainContext.insert(item)
        editor.begin(item)
        #expect(editor.text == item.content && editor.itemID == item.itemID)
        editor.text = "Edited"
        editor.begin(item)
        #expect(editor.text == "Edited")
        editor.cancel()
        item.contentType = .image
        editor.begin(item)
        #expect(editor.itemID == nil && editor.text.isEmpty)
    }

    @Test("横长截图的尺寸来自原图，不拿列表缩略图冒充原图")
    func originalImageCaption() async throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        func png(_ width: Int, _ height: Int) throws -> Data {
            let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
            return try #require(image?.representation(using: .png, properties: [:]))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try png(1582, 100).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let item = ClipItem(content: "[Image]", contentType: .image, imageData: try png(1024, 65))
        item.originalImageFilePath = url.path
        item.displayTitle = "Image (1582×100)"
        db.mainContext.insert(item)
        for compact in [true, false] {
            let caption = StudioPreviewCaption(item: item, compact: compact)
            let label = await caption.summary()
            #expect(label.contains("1582 × 100"))
            #expect(!label.contains("1024"))
        }
        withExtendedLifetime(db) {}
    }

    @Test("快捷面板单选按实际打开目标提示快捷键，敏感记录保留预览")
    func selectionShortcuts() throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        defer { withExtendedLifetime(db) {} }
        let reveal = PreviewReveal()
        let cases: [(ClipContentType, String, PanelSelectionShortcut?)] = [
            (.file, "/", .finder), (.text, " / ", .finder), (.document, #filePath, .finder),
            (.archive, #filePath, .finder), (.application, #filePath, .finder),
            (.link, "https://example.invalid/", .link), (.code, "let x = 1", .edit),
            (.text, "hello", .edit), (.file, #filePath + "/missing", nil),
            (.image, "[Image]", nil), (.audio, "voice", nil), (.video, "movie", nil)
        ]
        for (kind, value, expected) in cases {
            let item = ClipItem(content: value, contentType: kind)
            db.mainContext.insert(item)
            #expect(PanelSelectionShortcut.resolve(item, reveal: reveal, pinned: false) == expected)
            #expect(PanelSelectionShortcut.resolve(item, reveal: reveal, pinned: true) == (expected == .edit ? nil : expected))
            item.isSensitive = true
            #expect(PanelSelectionShortcut.resolve(item, reveal: reveal, pinned: false) == nil)
            reveal.itemID = item.itemID
            #expect(PanelSelectionShortcut.resolve(item, reveal: reveal, pinned: false) == expected)
            #expect(PanelSelectionShortcut.resolve(item, reveal: reveal, pinned: true) == (expected == .edit ? nil : expected))
            reveal.hide(item.itemID)
            OptionKeyMonitor.shared.isOptionPressed = true
            #expect(PanelSelectionShortcut.resolve(item, reveal: reveal, pinned: false) == expected)
            OptionKeyMonitor.shared.isOptionPressed = false
            #expect(PanelSelectionShortcut.resolve(item, reveal: reveal, pinned: false) == nil)
        }
        #expect(PanelSelectionShortcut.finder.key == "⌘O")
        #expect(PanelSelectionShortcut.link.key == "⌘O")
        #expect(PanelSelectionShortcut.edit.key == "⌘E")
    }

    @Test func footerFitsLongTitlesAndAnnouncesOnlyUsableKeys() {
        _ = NSApplication.shared
        for pinned in [false, true] {
            let labels = [
                PanelActionLabel(title: "Vorschau vergrößern", symbol: "eye", key: "Leertaste", pinned: pinned),
                PanelActionLabel(title: "Показать в Finder", symbol: "folder", key: "⌘O", pinned: pinned),
                PanelActionLabel(title: "Aktionen", symbol: "ellipsis.circle", key: "⌘K", pinned: pinned),
                PanelActionLabel(title: "Сохранить в папку", symbol: "doc.on.clipboard", key: "↩", pinned: pinned)
            ]
            for label in labels {
                #expect(label.shortcut == (pinned ? nil : label.key))
                #expect(label.helpText.contains(label.title))
                #expect(label.helpText.contains(label.key!) == !pinned)
            }
            for size in [DynamicTypeSize.medium, .accessibility3] {
                let footer = HStack(spacing: 2) {
                    labels[0]
                    labels[1].layoutPriority(1)
                    labels[2]
                    labels[3]
                }.environment(\.dynamicTypeSize, size)
                let host = NSHostingController(rootView: footer)
                for width in [230.0, 266.0, 520.0] {
                    let measured = host.sizeThatFits(in: NSSize(width: width, height: 40))
                    #expect(measured.width <= width)
                    #expect(measured.height <= 40)
                }
            }
        }
    }

    @Test func compactFooterKeepsAllFourButtonsVisible() async throws {
        @MainActor final class Frames {
            var values = [Int: CGRect]()
        }
        _ = NSApplication.shared
        for pinned in [false, true] {
            let labels = [
                PanelActionLabel(title: "Vorschau vergrößern", symbol: "eye", key: "Leertaste", pinned: pinned),
                PanelActionLabel(title: "Показать в Finder", symbol: "folder", key: "⌘O", pinned: pinned),
                PanelActionLabel(title: "Aktionen", symbol: "ellipsis.circle", key: "⌘K", pinned: pinned),
                PanelActionLabel(title: "Сохранить в папку", symbol: "doc.on.clipboard", key: "↩", pinned: pinned)
            ]
            let frames = Frames()
            let footer = HStack(spacing: 2) {
                ForEach(labels.indices, id: \.self) { index in
                    Button(action: {}) { labels[index] }
                        .buttonStyle(StudioPress())
                        .modifier(PanelActionAccessibility(label: labels[index]))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { rect in
                            frames.values[index] = rect
                        }
                        .layoutPriority(index == 1 ? 1 : 0)
                }
            }.environment(\.dynamicTypeSize, .accessibility3)
            let window = NSWindow(contentRect: CGRect(x: -15000, y: -15000, width: 230, height: 40),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            let host = NSHostingView(rootView: footer)
            host.sizingOptions = []
            window.contentView = host
            window.orderBack(nil)
            defer { window.close() }
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            for _ in 0..<20 where frames.values.count < 4 {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(frames.values.count == 4)
            var previous: CGFloat = 0
            for index in labels.indices {
                let frame = try #require(frames.values[index])
                #expect(frame.width >= 30 && frame.height >= 30)
                #expect(frame.minX >= previous && frame.maxX <= 231)
                #expect(frame.minY >= -1 && frame.maxY <= 41)
                previous = frame.maxX
            }
        }
    }

    @Test func shelfPeekHidesActionsWhenFocusDiffersFromPick() throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        defer { withExtendedLifetime(db) {} }
        let path = ClipItem(content: "/", contentType: .file)
        let text = ClipItem(content: "hello", contentType: .text)
        db.mainContext.insert(path)
        db.mainContext.insert(text)
        let rows = [path.persistentModelID, text.persistentModelID]
        var picks = PanelSelection()
        for (checked, preview) in [(rows[0], rows[1]), (rows[1], rows[0])] {
            picks.select(checked)
            picks.space(order: rows)
            picks.focus = preview
            #expect(picks.isPicking && picks.ids == [checked])
            #expect(!picks.showsShelfActions(for: preview))
            picks.space(order: rows)
            #expect(!picks.showsShelfActions(for: preview))
            picks.space(order: rows)
            picks.focus = checked
            #expect(picks.showsShelfActions(for: checked))
        }
    }

    @Test func sensitiveZoomDisplaysLiteralText() throws {
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        defer { withExtendedLifetime(db) {} }
        for (kind, value) in [(ClipContentType.link, "https://example.invalid/"), (.text, "/")] {
            let item = ClipItem(content: value, contentType: kind)
            db.mainContext.insert(item)
            let pane = QuickPreviewPane(item: item, presentation: .zoom)
            #expect(!pane.sensitiveTextZoom)
            item.isSensitive = true
            #expect(pane.sensitiveTextZoom)
            #expect(!QuickPreviewPane(item: item).sensitiveTextZoom)
        }
    }

    @Test func sensitiveTextAllowsLocalZoomOnly() throws {
        let option = OptionKeyMonitor.shared
        let old = option.isOptionPressed
        defer { option.isOptionPressed = old }
        option.isOptionPressed = false
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: "Private", contentType: .text)
        db.mainContext.insert(item)
        item.isSensitive = true
        let menu = CommandPaletteContent(item: item, isMultiSelected: false, onAction: { _ in },
                                         onDismiss: {}, host: .quick)
        #expect(menu.actions.contains(.zoom))
        #expect(!menu.keycaps(for: .zoom, digit: nil).isEmpty)
        let helper = QuickLookHelper.shared
        let inline = PreviewReveal()
        let local = helper.zoomReveal(for: item, from: inline)
        #expect(local.itemID == item.itemID)
        #expect(inline.itemID == nil)
        #expect(helper.openRoute(for: item, reveal: inline) == nil)
        #expect(helper.previewRoute(for: item, reveal: inline) == nil)
        let image = ClipItem(content: "[Image]", contentType: .image)
        db.mainContext.insert(image)
        image.isSensitive = true
        let locked = CommandPaletteContent(item: image, isMultiSelected: false, onAction: { _ in },
                                           onDismiss: {}, host: .quick)
        #expect(!locked.actions.contains(.zoom))
        #expect(!helper.allowsZoom(image, reveal: local))
        #expect(!helper.allowsPreview(image, reveal: local))
        local.hide(item.itemID)
        #expect(local.itemID == nil)
        option.isOptionPressed = true
        let held = helper.zoomReveal(for: item, from: inline)
        option.isOptionPressed = false
        #expect(!helper.allowsPreview(item, reveal: held))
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
                                         onDismiss: {}, host: .quick)
        #expect(Array(menu.actions.prefix(6)) == [.paste, .copy, .zoom, .pin(isPinned: false), .addToRelay, .delete])
        #expect(menu.actions.contains(.pasteAndDestroy))
        #expect(menu.keycaps(for: .zoom, digit: nil) == [L10n.tr("relay.settings.postPasteKey.space")])
        #expect(menu.keycaps(for: .addToRelay, digit: nil) == ["R"])
        #expect(menu.keycaps(for: .copy, digit: nil) == ["⌘", "C"])
        #expect(menu.keycaps(for: .delete, digit: nil) == ["⌘", "⌫"])
        #expect(CommandPaletteContent.rowDuration(index: 0, down: true) < CommandPaletteContent.rowDuration(index: 6, down: true))
        #expect(CommandPaletteContent.rowDuration(index: 0, down: false) > CommandPaletteContent.rowDuration(index: 6, down: false))
        let card = menu.frame(width: CommandPaletteContent.cardWidth).frame(maxHeight: 390).fixedSize(horizontal: false, vertical: true)
        let probe = NSHostingView(rootView: card)
        probe.sizingOptions = [.intrinsicContentSize]
        probe.frame = CGRect(x: 0, y: 0, width: 304, height: 376)
        probe.layoutSubtreeIfNeeded()
        #expect(probe.intrinsicContentSize.width == 304)
        #expect(probe.intrinsicContentSize.height == 376)
    }

    private func findTable(_ view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
            if let table = findTable(child) { return table }
        }
        return nil
    }
}
