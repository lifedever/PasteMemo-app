import AppKit
import SwiftUI
import Testing
@testable import PasteMemo

@Suite("Settings layout")
@MainActor
struct SettingsLayoutTests {
    @Test("The initial window matches the 974 × 660 design, with a 674 pt content column")
    func defaultLayout() {
        let size = SettingsRoot.defaultSize
        let layout = SettingsLayout(width: size.width, height: size.height)
        #expect(size == CGSize(width: 974, height: 660))
        #expect(SettingsRoot.initialSize(in: CGSize(width: 1512, height: 949)) == size)
        #expect(SettingsRoot.initialSize(in: CGSize(width: 1000, height: 760)) == CGSize(width: 850, height: 570))
        #expect(layout.short)
        #expect(!SettingsLayout(width: 974, height: 754).short)
        #expect(layout.sidebar + layout.inset == 271)
        #expect(layout.content == 674)
        #expect(!layout.collapsed)
        #expect(SettingsRoot.windowStyle.contains([.resizable, .fullSizeContentView]))
    }

    @Test("The old window width uses compact gutters, then folds the sidebar")
    func compactLayout() {
        let compact = SettingsLayout(width: 760)
        #expect(!compact.collapsed && compact.small)
        #expect(compact.inset == 20)
        let single = SettingsLayout(width: 540)
        #expect(single.collapsed && single.sidebar == 0 && single.inset == 14)
        #expect(single.content == 511)
    }

    @Test("The About subtitle stays on a single line at both sidebar widths")
    func aboutLabelHeight() {
        _ = NSApplication.shared
        for selected in [true, false] {
            let label = SettingsAboutLabel(selected: selected)
                .font(.system(size: 14, weight: selected ? .semibold : .medium))
            let wide = NSHostingView(rootView: label.frame(width: 115)).fittingSize
            let narrow = NSHostingView(rootView: label.frame(width: 82)).fittingSize
            #expect(narrow.height <= wide.height)
            #expect(narrow.height <= 37)
        }
    }

    @Test("Opening or restoring a window leaves search idle until requested")
    func searchFocusAndResize() throws {
        _ = NSApplication.shared
        let key = "SettingsLayoutTests." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: key))
        defer {
            NSWindow.removeFrame(usingName: key)
            prefs.removePersistentDomain(forName: key)
        }
        let initial = SettingsRoot.defaultSize
        let resized = CGSize(width: 861, height: 520)
        for size in [initial, resized] {
            let model = SettingsNavigationModel()
            let host = SettingsRoot.controller(size: initial, rootView: SettingsRoot()
                .environmentObject(model).defaultAppStorage(prefs))
            let window = CallbackWindow(contentRect: NSRect(origin: .zero, size: initial),
                                  styleMask: SettingsRoot.windowStyle, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.contentViewController = host
            window.setContentSize(initial)
            SettingsRoot.configure(window)
            window.restoreUserFrame(named: key)
            let origin = window.frame.origin
            window.setFrameOrigin(CGPoint(x: -10000, y: -10000))
            window.makeKeyAndOrderFront(nil)
            defer {
                window.contentViewController = nil
                window.close()
            }
            func settle() {
                window.displayIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.08))
            }
            settle()
            #expect(window.frame.size == size)
            let content = try #require(host.view.subviews.first)
            #expect(content.frame.size == size)
            #expect(content !== window.contentView)
            #expect(!(window.firstResponder is NSTextView))
            let find = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "f",
                charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3))
            #expect(window.performKeyEquivalent(with: find))
            settle()
            #expect(window.firstResponder is NSTextView)
            model.select(.general)
            settle()
            #expect(!(window.firstResponder is NSTextView))
            if size == resized {
                window.setContentSize(CGSize(width: 540, height: 520))
                settle()
                #expect(content.frame.size == CGSize(width: 540, height: 520))
                #expect(window.performKeyEquivalent(with: find))
                settle()
                #expect(window.firstResponder is NSTextView)
            }
            window.orderOut(nil)
            if size == initial {
                window.setFrame(NSRect(origin: origin, size: resized), display: false)
                #expect(UserDefaults.standard.string(forKey: "NSWindow Frame " + key) == nil)
                window.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification, object: window))
                window.setContentSize(initial)
            }
        }
    }

    @Test("Packaged artwork decodes, including the three remaining banner layers")
    func artwork() throws {
        for layer in SettingsArtwork.allCases {
            let url = try #require(layer.url)
            let image = try #require(NSImage(contentsOf: url))
            #expect(image.isValid)
            if [.memo, .photo, .clip].contains(layer) {
                let rep = try #require(image.representations.first)
                #expect(rep.pixelsWide == 972 && rep.pixelsHigh == 594)
            }
        }
    }

    @Test("A conditional row occupies exactly one row, without hidden spacing")
    func rowGeometry() {
        _ = NSApplication.shared
        func height(_ extra: Bool) -> CGFloat {
            let group = SettingsGroup {
                Toggle("A", isOn: .constant(true))
                if extra { Toggle("B", isOn: .constant(false)) }
            }
            .toggleStyle(SettingsSwitch())
            .frame(width: 674)
            return NSHostingView(rootView: group).fittingSize.height
        }
        #expect(height(false) == 47)
        #expect(height(true) == 92)
    }

    @Test("Both presentation styles reserve the same space when switching")
    func panelGeometry() {
        _ = NSApplication.shared
        for shelf in [true, false] {
            let view = QuickPanelPreview(shelf: shelf, top: false, animate: false).frame(width: 674)
            let height = NSHostingView(rootView: view).fittingSize.height
            #expect(abs(height - 267.45) < 1)
        }
    }

    @Test("Navigation and storage history clear stale search results")
    func searchNavigation() {
        let model = SettingsNavigationModel()
        model.search = "MCP"
        model.select(.general)
        #expect(model.search.isEmpty)
        model.select(.data)
        model.search = "OCR"
        model.push(.storageManage)
        #expect(model.search.isEmpty)
        model.search = "AI"
        model.goBack()
        #expect(model.search.isEmpty && model.subpage == nil)
        model.goForward()
        #expect(model.subpage == .storageManage)
    }

    @Test func mobileDevicesKeepsStorageNavigationIndependent() {
        let nav = SettingsNavigationModel()
        nav.select(.data)
        nav.push(.storageManage)
        nav.search = "iPhone"
        nav.select(.mobileDevices)
        #expect(nav.search.isEmpty && nav.subpage == nil)
        #expect(nav.title == L10n.tr("settings.mobileDevices"))
        for search in ["iPad", "iphone", L10n.tr("devices.pair"), L10n.tr("files.choose")] {
            #expect(SettingsCategory.mobileDevices.matches(search))
        }
        #expect(!SettingsCategory.data.matches(L10n.tr("devices.pair")))
        #expect(!SettingsCategory.mobileDevices.matches("WebDAV"))
        nav.goBack()
        #expect(nav.selection == .data && nav.subpage == .storageManage)
        nav.goForward()
        #expect(nav.selection == .mobileDevices && nav.subpage == nil)
    }

    @Test("Every category is reachable once, including the separate About button")
    func categories() {
        let visible = SettingsCategory.sidebarGroups.flatMap { $0 } + [.about]
        let expected = SettingsCategory.allCases.filter { $0 != .automation || ProManager.AUTOMATION_ENABLED }
        #expect(visible.count == expected.count)
        #expect(Set(visible) == Set(expected))
        for category in visible {
            #expect(category.matches(L10n.tr(category.titleKey)))
        }
        #expect(SettingsCategory.aiAgents.matches("mcp"))
        #expect(SettingsCategory.quickPanel.matches(L10n.tr("settings.quickPanelShelfEdge")))
        #expect(SettingsCategory.data.matches(L10n.tr("backup.section")))
        #expect(!SettingsCategory.general.matches("unrelated-search-6Q"))
    }
}
extension SettingsLayoutTests {
    @Test func mobileSidebarFitsWithAutomationAndKeepsSmallWindowsScrollable() {
        for groups in [[5, 3, 3, 2], [5, 2, 3, 2]] {
            for height: CGFloat in [660, 700, 701, 754] {
                let metrics = SidebarMetrics(height: height, groups: groups)
                #expect(metrics.reserved + metrics.row * CGFloat(groups.reduce(0, +)) <= height)
            }
            let small = SidebarMetrics(height: 420, groups: groups)
            #expect(small.row >= 29)
        }
        for term in ["iCloud", "Tailscale", L10n.tr("devices.direct"), L10n.tr("devices.download"), L10n.tr("devices.mobile")] {
            #expect(SettingsCategory.mobileDevices.matches(term))
        }
    }

    @Test("Selecting a sync method remembers one choice without inviting a device")
    func syncMethodSelection() throws {
        _ = NSApplication.shared
        let key = "SyncMethodTests." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName: key))
        defer { prefs.removePersistentDomain(forName: key) }
        var invitations = 0
        func picker(in view: NSView) -> NSSegmentedControl? {
            if let control = view as? NSSegmentedControl { return control }
            for child in view.subviews {
                if let control = picker(in: child) { return control }
            }
            return nil
        }
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 600, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        func mount() throws -> NSSegmentedControl {
            let host = NSHostingView(rootView: DeviceSyncChoices { invitations += 1 }.defaultAppStorage(prefs))
            window.contentView = host
            window.displayIfNeeded()
            host.layoutSubtreeIfNeeded()
            return try #require(picker(in: host))
        }
        let initial = try mount()
        #expect(initial.segmentCount == 2)
        #expect(initial.selectedSegment == 0)
        initial.selectedSegment = 1
        #expect(initial.sendAction(initial.action, to: initial.target))
        #expect(prefs.string(forKey: "recordSyncMethod") == "cloud")
        let restored = try mount()
        #expect(restored.selectedSegment == 1)
        restored.selectedSegment = 0
        #expect(restored.sendAction(restored.action, to: restored.target))
        #expect(prefs.string(forKey: "recordSyncMethod") == "direct")
        #expect(invitations == 0)
    }
}
