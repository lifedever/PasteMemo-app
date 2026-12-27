import AppKit
import SwiftData
import Testing
@testable import PasteMemo

@MainActor
struct QuickPanelToolbarTests {
    @Test("The presentation button accepts clicks on first open and after mode changes")
    func switchModes() throws {
        let controller = QuickPanelWindowController.shared
        let defaults = UserDefaults.standard
        let saved = [QuickPanelSettings.presentationKey, "quickPanelPosition.rx", "quickPanelPosition.ry",
                     "quickPanelPosition.screenID", "quickPanelSize.width", "quickPanelSize.height"]
            .map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        controller.warmUp(clipboardManager: .shared, modelContainer: db)
        let panel = try #require(controller.panel)
        panel.childWindows?.forEach { $0.alphaValue = 0 }
        panel.alphaValue = 0
        panel.orderBack(nil)
        defer { controller.dismiss() }
        let content = try #require(panel.contentView)
        func settle() {
            panel.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.12))
        }
        settle()
        let targets: [QuickPanelPresentation] = [.list, .shelf, .window, .shelf, .list, .window]
        for (index, target) in targets.enumerated() {
            let offset: CGFloat = [37, 29, 45][index % 3]
            let inset: CGFloat = [.list: 189, .window: 155, .shelf: 121][target]!
            if index == 2 {
                panel.orderOut(nil)
                panel.orderBack(nil)
                settle()
            }
            // Mouse-down must reach the content, even above the center of the button.
            // From the trailing edge: More, Pin, Shelf, Split, List, Select.
            let frame = try #require(content.superview)
            let y = panel.frame.height - offset
            for inset: CGFloat in [38, 75, 121, 155, 189, 222] {
                let hit = try #require(frame.hitTest(NSPoint(x: panel.frame.width - inset, y: y)))
                try #require(hit.isDescendant(of: content))
            }
            let point = NSPoint(x: panel.frame.width - inset, y: y)
            let before = controller.presentation
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                panel.sendEvent(event)
            }
            settle()
            try #require(controller.presentation != before)
            #expect(controller.presentation == target)
            #expect(QuickPanelSettings.presentation == controller.presentation)
            #expect(panel.isMovableByWindowBackground == (controller.presentation != .shelf))
        }
    }
}
