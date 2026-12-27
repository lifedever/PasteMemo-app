import AppKit
import SwiftUI
import Testing
@testable import PasteMemo

@MainActor
struct StoragePaneLayoutTests {
    @Test("存储详情页的最小高度不应超过设置窗口的默认高度")
    func groupFitsSettingsWindow() {
        _ = NSApplication.shared
        let pane = StorageGroupPane(key: .category(.text))
            .environmentObject(StorageModel())
        // 列表加载前就能复现。用零尺寸提议测量窗口需要满足的最小尺寸。
        let minimum = NSHostingController(rootView: pane).sizeThatFits(in: .zero)
        #expect(minimum.height <= 520)
    }
}
