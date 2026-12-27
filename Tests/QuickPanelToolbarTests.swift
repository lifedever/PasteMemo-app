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
        for (index, offset) in [CGFloat(30), 28, 18, 28, 38, 38].enumerated() {
            if index == 2 {
                panel.orderOut(nil)
                panel.orderBack(nil)
                settle()
            }
            // Mouse-down must reach the content, even above the center of the button.
            // From the trailing edge: More, Pin, Switch, Select.
            let frame = try #require(content.superview)
            let y = panel.frame.height - offset
            for inset: CGFloat in [32, 73, 106, 139] {
                let hit = try #require(frame.hitTest(NSPoint(x: panel.frame.width - inset, y: y)))
                try #require(hit.isDescendant(of: content))
            }
            let point = NSPoint(x: panel.frame.width - 106, y: y)
            let before = controller.presentation
            for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                panel.sendEvent(event)
            }
            settle()
            try #require(controller.presentation != before)
            #expect(QuickPanelSettings.presentation == controller.presentation)
            #expect(panel.isMovableByWindowBackground == (controller.presentation == .window))
        }
    }
}
