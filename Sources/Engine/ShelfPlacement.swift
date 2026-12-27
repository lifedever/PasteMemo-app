import CoreGraphics

/// 贴边条的摆放计算。纯逻辑，不碰窗口和 AX，方便单测。
///
/// 坐标一律是 AppKit 屏幕坐标：原点在主屏左下角，y 向上。
enum ShelfPlacement {
    enum Dock: Equatable {
        case top
        case bottom
    }

    /// 条离所贴那条边（程序坞上沿 / 菜单栏下沿）的距离
    static let edgeGap: CGFloat = 8
    /// 固定高度包含顶栏 53、卡片区 171（上 6、卡片 151、下 14）和底栏 40。
    static let height: CGFloat = 264

    /// 输入位置离条的上沿不到这么远，也算会被挡住：光标贴着条边很难看清
    static let coverMargin: CGFloat = 24

    /// 决定贴哪条边。「自动」默认贴底；贴底会挡住输入位置时改贴顶。
    /// - Parameter anchor: 光标位置；读不到光标时是输入框中心或鼠标位置；全都没有时为 nil。
    static func dock(preference: QuickPanelShelfEdge, anchor: CGPoint?, visibleFrame: CGRect) -> Dock {
        switch preference {
        case .bottom:
            return .bottom
        case .top:
            return .top
        case .auto:
            guard let anchor else { return .bottom }
            let bottomFrame = frame(dock: .bottom, height: height, visibleFrame: visibleFrame)
            return anchor.y <= bottomFrame.maxY + coverMargin ? .top : .bottom
        }
    }

    /// 横向铺满当前屏幕的可用区域，避开侧面的程序坞。
    static func frame(dock: Dock, height: CGFloat, visibleFrame: CGRect) -> CGRect {
        let y: CGFloat = switch dock {
        case .bottom: visibleFrame.minY + edgeGap
        case .top: visibleFrame.maxY - edgeGap - height
        }
        return CGRect(x: visibleFrame.minX, y: y.rounded(), width: visibleFrame.width, height: height)
    }
}
