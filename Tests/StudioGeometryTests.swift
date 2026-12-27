import AppKit
import SwiftUI
import SwiftData
import Testing
@testable import PasteMemo

@Suite("Studio native layout")
@MainActor
struct StudioGeometryTests {
    @Test("Shelf accounts for both chrome rows and the focus ring")
    func shelf() {
        let frame = ShelfPlacement.frame(dock: .bottom, height: ShelfPlacement.height,
                                        visibleFrame: CGRect(x: 0, y: 0, width: 1728, height: 1020))
        #expect(frame.width == 1120)
        #expect(frame.height == 53 + 6 + ShelfCardMetrics.height + 14 + 40)
        #expect(ShelfCardMetrics.height == 151)
        #expect(ShelfCardMetrics.metaHeight == 33)
        #expect([ShelfCardMetrics.narrowWidth, ShelfCardMetrics.mediumWidth, ShelfCardMetrics.wideWidth] == [146, 182, 216])
    }
    @Test("Explicit multi-select toggles a row without pasting or intercepting control-click")
    func picking() {
        let id = ClipItem(content: "demo", contentType: .text).persistentModelID
        var clicks = QuickPanelClicks()
        for single in [true, false] {
            #expect(clicks.action(for: id, singleClick: single, flags: [], picking: true, time: 1, clickCount: 1) == .toggle)
            #expect(clicks.action(for: id, singleClick: single, flags: .control, picking: true, time: 1, clickCount: 1) == .ignore)
            #expect(clicks.action(for: id, singleClick: single, flags: .shift, picking: true, time: 1, clickCount: 1) == .extend)
        }
    }

    @Test("The shared glass tool has a stable hit area for all accent colors")
    func toolbar() {
        _ = NSApplication.shared
        for accent in SettingsAccent.allCases {
            let control = StudioIcon(symbol: "checklist", title: "Select", active: true) {}
                .environment(\.studioAccent, accent)
            #expect(NSHostingView(rootView: control).fittingSize == CGSize(width: 32, height: 32))
        }
        #expect(MainWindowView.defaultSize == CGSize(width: 1024, height: 624))
    }

    @Test("AppKit honors the three opening column widths without pinning either divider")
    func openingColumns() async throws {
        _ = NSApplication.shared
        let domain = "StudioOpening-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let size = MainWindowView.defaultSize
        let root = HSplitView {
            Color.clear.frame(minWidth: 160, idealWidth: 191, maxWidth: 220)
            Color.clear.frame(minWidth: 250, idealWidth: 318, maxWidth: 450)
                .background(MainSplitSizing(defaults: defaults))
            Color.clear.frame(maxWidth: .infinity).layoutPriority(1)
        }
        let controller = SettingsRoot.controller(size: size, rootView: root)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentViewController = controller
        window.setContentSize(size)
        controller.view.layoutSubtreeIfNeeded()
        // Wait for the AppKit layout pass queued by the anchor’s updateNSView.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        controller.view.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView { return split }
            return view.subviews.lazy.compactMap { find($0) }.first
        }
        let split = try #require(find(controller.view))
        let sizes = split.arrangedSubviews.map { $0.frame.width }
        try #require(sizes.count == 3)
        #expect((190.1...191.9).contains(sizes[0]))
        #expect((317.1...318.9).contains(sizes[1]))
        split.setPosition(176, ofDividerAt: 0)
        #expect(abs(split.arrangedSubviews[0].frame.width - 176) < 1)
    }

    @Test("Queue rows leave room for both action strips")
    func relayRowHeight() throws {
        _ = NSApplication.shared
        let row = RelayRow(item: RelayItem(content: "Example"), previewRule: nil)
        #expect(NSHostingView(rootView: row.frame(width: 302)).fittingSize.height == 37)
        let model = RelayManager.shared
        let container = try ModelContainer(for: AutomationRule.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let card = RelayHeroCard(manager: model, drawerOpen: false, onToggleDrawer: {})
            .frame(width: 336).modelContainer(container)
        #expect(NSHostingView(rootView: card).fittingSize.height == 209)
    }

    @Test("Completed queue can resume from its last entry or replay without pasting")
    func replay() {
        let model = RelayManager.shared
        let saved = (model.items, model.currentIndex)
        defer { (model.items, model.currentIndex) = saved }
        model.items = [RelayItem(content: "first"), RelayItem(content: "second")]
        model.currentIndex = 0
        _ = model.advance()
        _ = model.advance()
        #expect(model.isQueueExhausted)
        model.jumpTo(index: 1)
        #expect(model.currentItem?.content == "second")
        model.restartQueue()
        #expect(model.currentIndex == 0 && model.currentItem?.content == "first")
        #expect(model.items.last?.state == .pending)
    }

    @Test("Window divides history at 44 percent of the available width")
    func quick() {
        let state = QuickPanelLayoutState(width: 790)
        #expect(state.shouldShowPreview)
        #expect(state.historyWidth == 348)
        state.width = 480
        #expect(!state.shouldShowPreview && state.historyWidth == 480)
    }
}
