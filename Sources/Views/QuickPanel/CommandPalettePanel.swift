import AppKit
import SwiftUI

/// ⌘K 快捷操作菜单的独立浮窗。
///
/// 普通窗口的菜单从操作胶囊或右上角展开；贴边条保留向屏幕中心展开的独立窗口。
///
/// 玻璃与投影，三条规则全部是 macOS 26.6 上实测出来的：
///   - 卡片必须是 key window。非 key 时 `.glassEffect` 在这个子窗口里只有主面板第二次
///     及以后打开才活，首次打开永远是一块平灰、没有边缘高光（就是「⌘K 弹出来是灰的，
///     点一下条目才变玻璃」）；成为 key 后首次打开就正常（剖面边缘 249→246 的高光
///     梯度）。它是 nonactivating 面板，makeKey 不会激活 App；菜单键盘事件走本地
///     monitor、不依赖 key 状态；关闭时把 key 还给主面板。
///   - 投影不能画在卡片窗口里。SwiftUI `.shadow` 套在玻璃上会把子树离屏光栅化、背景
///     采样失效，卡片退化成实色。系统窗口投影（hasShadow）能用，但它贴着边缘有一圈
///     深色接触线，小卡片上看着就是一道边框。
///   - 投影画在另一个透明子窗口里：shadowPath 散射 + 奇偶遮罩掏空卡片内部，卡片窗口
///     里只剩玻璃宿主视图。效果就是 Raycast / 系统通知那种柔和散射、无边线。
@MainActor
final class CommandPalettePanel {
    enum Host { case quick, main }
    static let shared = CommandPalettePanel(host: .quick)
    static let mainWindow = CommandPalettePanel(host: .main)
    let host: Host
    private var stage: PaletteStage?
    private var shadowStage: PaletteStage?
    private var previousAlpha: CGFloat?

    private var panel: NSPanel?
    /// 只画投影的透明子窗口，垫在卡片窗口下面。系统窗口投影贴着边缘有一圈深色
    /// 接触线，小卡片上看着就是一道边框；自己画的散射没有这条线。
    private var shadowPanel: NSPanel?
    private var onDismiss: (() -> Void)?
    private var occlusionObserver: NSObjectProtocol?
    /// 投影窗口比卡片大出的一圈，容纳投影的散射范围。
    private static let shadowPad: CGFloat = DiffuseShadow.pad
    static let cornerRadius: CGFloat = 20
    static let willClose = Notification.Name("PasteMemo.paletteWillClose")
    private var departing: (card: NSPanel, shadow: NSPanel?)?
    private var opensDown = false
    private var pivot: CGFloat = 0.75
    private var interruptedExit: CATransform3D?
    private var generation = 0

    /// 主面板的 resignKey 监听用它判断「key 是被自家菜单拿走的」，不当成用户点了别处。
    var panelWindow: NSWindow? { panel }

    // 贴边条滑入时屏幕坐标会变化，只存窗口内的卡片位置。
    var shelfCard: CGRect = .zero
    weak var toolbarAnchor: NSView?
    private var resignKeyObserver: NSObjectProtocol?
    /// Clicks outside the card close it, as for any menu: inside the app (the quick panel's
    /// list, …) via the local monitor, in other apps via the global one.
    private var localClickMonitor: Any?
    private var globalClickMonitor: Any?
    private var closedByClickAt: Date?

    /// The card was just closed by a mouse-down outside it. The footer's ⌘K button checks
    /// this: its click closes the card on mouse-down, and toggling on mouse-up would open
    /// it again straight away.
    var wasJustClosedByClick: Bool {
        guard let closedByClickAt else { return false }
        return Date().timeIntervalSince(closedByClickAt) < 0.5
    }

    private init(host: Host) { self.host = host }

    var isVisible: Bool { panel?.isVisible == true }

    func show<Content: View>(
        content: Content,
        width: CGFloat,
        parent: NSWindow,
        fromToolbar: Bool,
        shelfDock: ShelfPlacement.Dock?,
        onDismiss: @escaping () -> Void
    ) {
        if let departure = departing {
            interruptedExit = (departure.card.contentView as? PaletteStage)?.currentPose
            previousAlpha = departure.card.alphaValue
            finishDeparture()
        }
        self.onDismiss = onDismiss
        opensDown = shelfDock.map { $0 == .top } ?? fromToolbar

        let contentSize = NSSize(width: width, height: CommandPaletteContent.cardHeight)
        let sourceX: CGFloat? = toolbarAnchor.flatMap { anchor in
            guard anchor.window === parent else { return nil }
            return parent.convertToScreen(anchor.convert(anchor.bounds, to: nil)).midX
        }
        let frame = shelfDock == nil
            ? Self.actionFrame(size: contentSize, parent: parent.frame, screen: parent.screen?.visibleFrame ?? parent.frame,
                               toolbar: fromToolbar, sourceX: sourceX)
            : frameNextToCard(size: contentSize, card: parent.convertToScreen(shelfCard))
        pivot = sourceX.map { max(0, min(1, ($0 - frame.minX) / width)) } ?? (fromToolbar ? 1 - 17 / width : 0.68)
        let windowFrame = frame.insetBy(dx: -PaletteStage.inset, dy: -PaletteStage.inset)
        let shadowFrame = frame.insetBy(dx: -Self.shadowPad, dy: -Self.shadowPad)
        // 位置变化只更新现有的内容与坐标，保留搜索焦点和进行中的弹性动画。
        if let panel, let hosting = stage?.content as? NSHostingView<AnyView> {
            hosting.rootView = AnyView(content)
            panel.setFrame(windowFrame, display: false)
            shadowPanel?.setFrame(shadowFrame, display: false)
            return
        }
        generation += 1
        let hosting = NSHostingView(rootView: AnyView(content))
        hosting.sizingOptions = []
        hosting.safeAreaRegions = []
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = Self.cornerRadius
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        let stage = PaletteStage(content: hosting, size: contentSize)
        self.stage = stage
        let level: NSWindow.Level = host == .quick ? .statusBar + 1 : parent.level

        // 投影窗口先挂、先 orderFront，卡片窗口随后压在它上面。两个都是主面板的
        // 子窗口，面板移动/关闭时自动跟随。
        let shadowPanel = DiffuseShadow.makePanel(level: level)
        let shadowStage = PaletteStage(content: Self.makeShadowView(size: shadowFrame.size),
                                       size: shadowFrame.size, inset: 0)
        self.shadowStage = shadowStage
        shadowPanel.contentView = shadowStage
        shadowPanel.setFrame(shadowFrame, display: false)
        // 投影比卡片早约 40ms 上屏（卡片内容要等窗口合成完再挂），先隐着，和卡片
        // 一起在 present 里淡入，否则会先闪出一圈没有卡片的影子。
        shadowPanel.alphaValue = 0
        if shadowPanel.parent == nil {
            parent.addChildWindow(shadowPanel, ordered: .above)
        }
        shadowPanel.orderFront(nil)
        self.shadowPanel = shadowPanel

        let panel = makePanel()
        panel.level = level
        panel.appearance = parent.effectiveAppearance
        panel.setFrame(windowFrame, display: false)
        if panel.parent == nil {
            // 作为子窗口挂上去：主面板移动/关闭时自动跟随，不用自己监听。
            parent.addChildWindow(panel, ordered: .above)
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        panel.order(.above, relativeTo: shadowPanel.windowNumber)
        attachContent(stage, to: panel)
        installClickMonitors()

        if host == .quick { QuickPanelWindowController.shared.setPaletteHoldsKey(true) }
        if resignKeyObserver == nil {
            // 卡片把 key 丢给了别的窗口（用户点了别的 App）：主面板此时拒绝成为 key、
            // 收不到自己的 didResignKey，替它走一遍同样的失焦逻辑。
            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
            ) { [weak self, weak panel] _ in
                MainActor.assumeIsolated {
                    guard let self, let panel, let parent = panel.parent else { return }
                    if self.host == .main { self.onDismiss?() }
                    else if NSApp.keyWindow !== parent { QuickPanelWindowController.shared.handleResignKey() }
                }
            }
        }
    }

    /// 投影视图与投影窗口的做法见 DiffuseShadow，主面板共用。
    private static func makeShadowView(size: NSSize) -> NSView {
        DiffuseShadow.makeView(size: size, cornerRadius: cornerRadius)
    }

    /// 玻璃内容等窗口真正被窗口服务器合成之后再挂上去：新建的窗口在 `orderFront`
    /// 刚返回时 occlusionState 还不含 .visible，约 40ms 后才变。
    private func attachContent(_ hosting: PaletteStage, to panel: NSPanel) {
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        let ticket = generation
        if panel.occlusionState.contains(.visible) {
            DispatchQueue.main.async { [weak self, weak panel] in
                guard let panel, self?.generation == ticket else { return }
                self?.present(hosting, in: panel)
            }
            return
        }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main
        ) { [weak self, weak panel] _ in
            MainActor.assumeIsolated {
                guard let panel, self?.generation == ticket, panel.occlusionState.contains(.visible) else { return }
                if let obs = self?.occlusionObserver {
                    NotificationCenter.default.removeObserver(obs)
                    self?.occlusionObserver = nil
                }
                self?.present(hosting, in: panel)
            }
        }
    }

    /// 玻璃采样期：内容挂上后先在全透明状态停这么久再开始淡入。玻璃第一帧按外观
    /// 画一版、背景采样回来才变成真玻璃，中间差一两帧；淡入从 0 起步的话文字会先于
    /// 玻璃被看到，卡片和内容像是分两次出现。两帧（约 33ms）够采样完成。
    static let glassSettleDelay: TimeInterval = 0.035

    // Animate the live glass layer. Its model transform stays at identity for hit testing.
    static func motion(opening: Bool, down: Bool, size: CGSize, pivot: CGFloat = 0.75) -> CAKeyframeAnimation {
        let animation = CAKeyframeAnimation(keyPath: "transform")
        // PaletteStage 使用 AppKit 的非翻转坐标，工具栏在上方，底部操作胶囊在下方。
        let direction: CGFloat = down ? 1 : -1
        func pose(_ x: CGFloat, _ y: CGFloat, _ lift: CGFloat) -> NSValue {
            let offset = (1 - y) * size.height / 2 + lift
            let translation = CATransform3DMakeTranslation((1 - x) * size.width * (pivot - 0.5), direction * offset, 0)
            return NSValue(caTransform3D: CATransform3DScale(translation, x, y, 1))
        }
        let rest = pose(1, 1, 0)
        if opening {
            animation.values = [pose(0.78, 0.68, 14), pose(1.014, 1.021, -2), rest]
            animation.keyTimes = [0, 0.68, 1]
            animation.duration = 0.26
            animation.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.2, 0.68, 0.25, 1),
                                         CAMediaTimingFunction(name: .easeInEaseOut)]
        } else {
            animation.values = [rest, pose(0.85, 0.77, 11)]
            animation.duration = 0.15
            animation.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.45, 0, 0.9, 0.65)]
            animation.fillMode = .forwards
            animation.isRemovedOnCompletion = false
        }
        return animation
    }

    private func present(_ hosting: PaletteStage, in panel: NSPanel) {
        guard panel === self.panel else { return }
        // “快捷面板启动动画”只管理外层窗口。操作菜单是独立的交互反馈。
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? (previousAlpha ?? 0) : 1
        previousAlpha = nil
        shadowPanel?.alphaValue = panel.alphaValue
        hosting.installCard(in: panel)
        guard animate else { interruptedExit = nil; return }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.glassSettleDelay) { [weak self, weak panel, weak hosting] in
            guard let self, let panel, panel === self.panel, let hosting, panel.contentView === hosting else { return }
            let entry = Self.motion(opening: true, down: opensDown, size: hosting.content.bounds.size, pivot: pivot)
            if let interruptedExit {
                entry.values = [NSValue(caTransform3D: interruptedExit),
                                NSValue(caTransform3D: CATransform3DMakeScale(1.012, 1.012, 1)),
                                NSValue(caTransform3D: CATransform3DIdentity)]
                entry.keyTimes = [0, 0.74, 1]
                entry.duration = 0.185
                self.interruptedExit = nil
            }
            hosting.play(entry)
            shadowStage?.play(entry)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = entry.duration * 0.68
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
                shadowPanel?.animator().alphaValue = 1
            }
        }
    }

    private func installClickMonitors() {
        guard localClickMonitor == nil else { return }
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.window === panel, self.stage?.containsCard(event.locationInWindow) == true { return event }
            self.closeForClickOutside()
            // The click still does what it was for (selects the row it landed on, …)
            return event
        }
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in self?.closeForClickOutside() }
        }
    }

    private func removeClickMonitors() {
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        localClickMonitor = nil
        globalClickMonitor = nil
    }

    private func closeForClickOutside() {
        guard isVisible, let onDismiss else { return }
        closedByClickAt = Date()
        onDismiss()
    }

    func hide(animated: Bool = true) {
        if !animated { finishDeparture() }
        guard let panel else { return }
        generation += 1
        removeClickMonitors()
        if let observer = occlusionObserver { NotificationCenter.default.removeObserver(observer) }
        occlusionObserver = nil
        if let observer = resignKeyObserver { NotificationCenter.default.removeObserver(observer) }
        resignKeyObserver = nil
        NotificationCenter.default.post(name: Self.willClose, object: self)
        let shadow = shadowPanel
        departing = (panel, shadow)
        self.panel = nil
        shadowPanel = nil
        onDismiss = nil
        panel.ignoresMouseEvents = true
        if host == .quick { QuickPanelWindowController.shared.setPaletteHoldsKey(false) }
        else if animated && panel.isKeyWindow && NSApp.isActive { panel.parent?.makeKey() }
        let cardStage = stage, dropShadow = shadowStage
        stage = nil
        shadowStage = nil
        guard animated, panel.isVisible, panel.alphaValue > 0, let cardStage, let layer = cardStage.motionLayer,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            finishDeparture()
            return
        }
        let exit = Self.motion(opening: false, down: opensDown, size: layer.bounds.size, pivot: pivot)
        if let current = cardStage.currentPose, let last = exit.values?.last {
            exit.values = [NSValue(caTransform3D: current), last]
        }
        cardStage.play(exit)
        dropShadow?.play(exit)
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = exit.duration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
            shadow?.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let panel, self?.departing?.card === panel else { return }
                self?.finishDeparture()
            }
        })
    }

    private func finishDeparture() {
        guard let old = departing else { return }
        departing = nil
        for child in [old.card, old.shadow].compactMap({ $0 }) {
            child.parent?.removeChildWindow(child)
            child.orderOut(nil)
            child.contentView = nil
        }
    }

    private func makePanel() -> NSPanel {
        let panel = KeyablePalettePanel(
            contentRect: .zero,
            // nonactivatingPanel：不激活 App。canBecomeKey 由子类放开，见类注释。
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // 投影由独立子窗口画（见 show），系统投影贴边有一圈深色接触线
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    static func actionFrame(size: CGSize, parent: CGRect, screen: CGRect, toolbar: Bool, sourceX: CGFloat? = nil) -> CGRect {
        let trailing = parent.maxX - size.width - (toolbar ? 21 : 12)
        let x = sourceX.map { min(trailing, $0 - size.width / 2) } ?? trailing
        let y = toolbar ? parent.maxY - 63 - size.height : parent.minY + 64
        return CGRect(x: max(screen.minX + 9, min(x, screen.maxX - size.width - 9)),
                      y: max(screen.minY + 9, min(y, screen.maxY - size.height - 9)),
                      width: size.width, height: size.height)
    }
}

extension CommandPalettePanel {
    /// 贴边条：菜单左边对齐选中卡片，贴顶时挂在卡片下面、贴底时挂在上面，朝屏幕中间展开。
    /// 卡片靠近屏幕右边时往左挪，整个菜单留在屏幕里。
    fileprivate func frameNextToCard(size: NSSize, card: CGRect) -> NSRect {
        let gap: CGFloat = 8
        let screen = NSScreen.screens.first { $0.frame.intersects(card) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? card
        let x = min(max(card.minX, visible.minX + gap), visible.maxX - size.width - gap)
        var y: CGFloat
        if !opensDown {
            y = card.maxY + gap
            if y + size.height > visible.maxY - gap { y = visible.maxY - gap - size.height }
        } else {
            y = card.minY - gap - size.height
            if y < visible.minY + gap { y = visible.minY + gap }
        }
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}

/// 无边框面板默认拒绝成为 key；放开它，玻璃才能在首次打开时就正常渲染（见类注释）。
private final class KeyablePalettePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// 不能直接缩放与窗口等大的根图层。回弹时它会越过窗口边界被裁切，
/// SwiftUI 的布局更新也会重设该图层。保留一圈完全透明的空间，只动画中间的子视图。
@MainActor
final class PaletteStage: NSView {
    static let inset: CGFloat = 12
    let content: NSView
    private let motionView = NSView()
    var motionLayer: CALayer? { motionView.layer }

    init(content: NSView, size: CGSize, inset: CGFloat = PaletteStage.inset) {
        self.content = content
        super.init(frame: CGRect(origin: .zero, size: CGSize(width: size.width + inset * 2,
                                                            height: size.height + inset * 2)))
        wantsLayer = true
        motionView.frame = bounds.insetBy(dx: inset, dy: inset)
        motionView.wantsLayer = true
        addSubview(motionView)
        content.frame = motionView.bounds
        motionView.addSubview(content)
    }

    required init?(coder: NSCoder) { nil }

    func installCard(in panel: NSPanel) {
        panel.contentView = self
        layoutSubtreeIfNeeded()
    }

    /// 仅主动搜索时同步挂载输入框并交接焦点，不能让紧接着的首键落到面板上。
    func focusSearch() {
        guard let panel = window else { return }
        content.layoutSubtreeIfNeeded()
        // 菜单内唯一可编辑的控件是「搜索操作」。仅在卡片内查找，避开父窗口的搜索框。
        func searchField(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for child in view.subviews {
                if let field = searchField(in: child) { return field }
            }
            return nil
        }
        if let field = searchField(in: content), field.currentEditor() == nil {
            panel.makeFirstResponder(field)
        }
    }

    func containsCard(_ point: NSPoint) -> Bool {
        motionView.frame.contains(point)
    }

    // AppKit 首帧可能把视图的锚点放回左下角。保持它管理的 frame/anchorPoint 不变，
    // 只转换动画值；卡片和投影的尺寸不同，分别按各自的中心计算。
    private func convertPose(_ pose: CATransform3D, layer: CALayer, toLayer: Bool) -> CATransform3D {
        var result = pose
        let direction: CGFloat = toLayer ? 1 : -1
        result.m41 += direction * (1 - pose.m11) * layer.bounds.width * (0.5 - layer.anchorPoint.x)
        result.m42 += direction * (1 - pose.m22) * layer.bounds.height * (0.5 - layer.anchorPoint.y)
        return result
    }

    var currentPose: CATransform3D? {
        guard let layer = motionLayer, let live = layer.presentation() else { return nil }
        return convertPose(live.transform, layer: live, toLayer: false)
    }

    func play(_ motion: CAKeyframeAnimation) {
        guard let layer = motionLayer, let poses = motion.values as? [NSValue],
              let adjusted = motion.copy() as? CAKeyframeAnimation else { return }
        adjusted.values = poses.map { NSValue(caTransform3D: convertPose($0.caTransform3DValue, layer: layer, toLayer: true)) }
        layer.add(adjusted, forKey: "palette")
    }
}
