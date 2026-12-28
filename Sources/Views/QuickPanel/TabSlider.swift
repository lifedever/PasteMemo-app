import SwiftUI
import AppKit

/// 顶部选中标签和底栏主按钮共用配色。标签把着色交给玻璃，按钮在已有玻璃上平涂。
struct PanelHighlight {
    let tint: Color
    let base: Color
}

extension SettingsAccent {
    func panelHighlight(dark: Bool) -> PanelHighlight {
        if self == .nativeClear {
            return PanelHighlight(tint: selectionTint(dark: dark, glass: true), base: .clear)
        }
        return PanelHighlight(tint: color.opacity(dark ? 0.17 : 0.10), base: color.opacity(0.025))
    }

    var legacyPanelHighlight: Color { color.opacity(self == .nativeClear ? 0.18 : 0.075) }
}

/// 按键事件先把动画交给合成器，主线程随后才能开始切换列表和瀑布流。
/// 不持有窗口。SwiftUI 重建标签栏时由新宿主接手。
@MainActor
final class TabSliderDriver {
    weak var stage: TabSliderStage?

    func select(_ rect: CGRect?, reduced: Bool) {
        guard let rect, let stage, stage.window != nil else { return }
        stage.place(rect, animated: !reduced)
        CATransaction.flush()
    }
}

final class TabSliderStage: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    let capsule = NSView()
    private var target: CGRect?
    private static let motion = "tab.slide"

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        capsule.wantsLayer = true
        addSubview(capsule)
    }

    required init?(coder: NSCoder) { nil }

    func place(_ rect: CGRect, animated: Bool) {
        guard rect.width > 0, rect.height > 0, let layer = capsule.layer else { return }
        guard target != rect else {
            if !animated { layer.removeAnimation(forKey: Self.motion) }
            return
        }
        let from = target == nil ? rect : (layer.presentation() ?? layer).frame
        target = rect
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: Self.motion)
        capsule.frame = rect
        if animated, from != rect, !from.isEmpty {
            let animation = CASpringAnimation(keyPath: "transform")
            let omega = 2 * CGFloat.pi / 0.3
            animation.stiffness = omega * omega
            animation.damping = 2 * 0.78 * omega
            animation.duration = animation.settlingDuration
            let anchor = layer.anchorPoint
            let dx = from.minX - rect.minX + (from.width - rect.width) * anchor.x
            let dy = from.minY - rect.minY + (from.height - rect.height) * anchor.y
            animation.fromValue = CATransform3DScale(CATransform3DMakeTranslation(dx, dy, 0),
                                                     from.width / rect.width, from.height / rect.height, 1)
            animation.toValue = CATransform3DIdentity
            layer.add(animation, forKey: Self.motion)
        }
        CATransaction.commit()
    }
}

@available(macOS 26, *)
struct TabSlider: NSViewRepresentable {
    let driver: TabSliderDriver
    let rect: CGRect
    let highlight: PanelHighlight
    let dragging: Bool
    let reduced: Bool

    func makeNSView(context: Context) -> TabSliderStage {
        let stage = TabSliderStage()
        let glass = NSGlassEffectView()
        glass.autoresizingMask = [.width, .height]
        stage.capsule.addSubview(glass)
        driver.stage = stage
        return stage
    }

    func updateNSView(_ stage: TabSliderStage, context: Context) {
        stage.place(rect, animated: !dragging && !reduced)
        stage.capsule.layer?.backgroundColor = NSColor(highlight.base).cgColor
        stage.capsule.layer?.cornerRadius = rect.height / 2
        if let glass = stage.capsule.subviews.first as? NSGlassEffectView {
            glass.cornerRadius = rect.height / 2
            glass.tintColor = NSColor(highlight.tint)
        }
    }
}
