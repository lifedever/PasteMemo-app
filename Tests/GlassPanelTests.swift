import SwiftUI
import Testing
@testable import PasteMemo

@MainActor
struct GlassPanelTests {
    @Test func layouts() throws {
        #expect(QuickPanelPresentation.allCases.map(\.rawValue) == ["list", "window", "shelf"])
        let state = QuickPanelLayoutState(width: 842)
        #expect(state.shouldShowPreview && state.historyWidth == 370)
        state.presentation = .shelf
        #expect(!state.shouldShowPreview)
        state.presentation = try #require(QuickPanelPresentation(rawValue: "list"))
        #expect(!state.shouldShowPreview && state.historyWidth == 842)
        state.temporaryPreview = true
        #expect(!state.shouldShowPreview && state.overlayPreview && state.historyWidth == 842)
        state.width = 480
        #expect(!state.shouldShowPreview && state.overlayPreview)
        state.temporaryPreview = false
        #expect(!state.overlayPreview)
        state.presentation = .window
        state.width = 619
        #expect(!state.shouldShowPreview)
        state.width = 620
        #expect(state.shouldShowPreview)
        let width = state.historyWidth
        state.temporaryPreview = true
        #expect(state.shouldShowPreview && state.overlayPreview && state.historyWidth == width)
        state.presentation = .shelf
        #expect(!state.overlayPreview)
    }
    @Test func geometry() {
        #expect(QuickClipRow.rowHeight(compact: true) == 47)
        #expect(QuickClipRow.rowHeight(compact: false) == 54)
        #expect(ShelfPlacement.height == 289)
        #expect(PANEL_CORNER_RADIUS == 27)
    }

    @Test func paletteGeometry() {
        let parent = CGRect(x: -1180, y: 98, width: 842, height: 594)
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 860)
        let size = CGSize(width: 272, height: 390)
        for top in [true, false] {
            let frame = CommandPalettePanel.actionFrame(size: size, parent: parent, screen: screen, toolbar: top)
            #expect(screen.contains(frame))
            #expect(frame.maxX == parent.maxX - (top ? 21 : 12))
            #expect(top ? frame.maxY == parent.maxY - 63 : frame.minY == parent.minY + 64)
        }
    }

    @Test func paletteMotion() throws {
        for down in [true, false] {
            let size = CGSize(width: 272, height: 390)
            let entry = CommandPalettePanel.motion(opening: true, down: down, size: size)
            let exit = CommandPalettePanel.motion(opening: false, down: down, size: size)
            #expect(entry.duration == 0.26 && exit.duration == 0.15)
            let poses = try #require(entry.values as? [NSValue])
            let end = try #require(exit.values?.last as? NSValue)
            #expect(poses.count == 3)
            #expect(poses[0].caTransform3DValue.m11 == 0.78)
            #expect(poses[1].caTransform3DValue.m22 > 1)
            #expect(CATransform3DIsIdentity(poses[2].caTransform3DValue))
            #expect(end.caTransform3DValue.m22 == 0.77)
            #expect((end.caTransform3DValue.m42 < 0) == down)
        }
    }
}
