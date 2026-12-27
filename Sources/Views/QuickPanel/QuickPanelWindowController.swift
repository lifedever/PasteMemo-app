import AppKit
import SwiftUI
import SwiftData

extension Notification.Name {
    static let quickPanelDidShow = Notification.Name("quickPanelDidShow")
    static let quickPanelWillDismiss = Notification.Name("quickPanelWillDismiss")
    static let quickPanelPinnedResignKey = Notification.Name("quickPanelPinnedResignKey")
    /// 置顶时全局 ⌘1–9 命中，userInfo["index"] 为 1–9，由 QuickPanelView 粘贴对应项（不关面板）
    static let quickPanelPasteDigit = Notification.Name("quickPanelPasteDigit")
    /// 置顶期间用户切到别的前台 App，粘贴目标已更新，QuickPanelView 据此刷新底部"粘贴到 X"
    static let quickPanelPasteTargetChanged = Notification.Name("quickPanelPasteTargetChanged")
}

private let DEFAULT_WIDTH: CGFloat = 790
private let DEFAULT_HEIGHT: CGFloat = 536
private let MIN_WIDTH: CGFloat = 360
private let MIN_HEIGHT: CGFloat = 420
let PANEL_CORNER_RADIUS: CGFloat = 22

/// 面板染色层的不透明度：盖在 behindWindow 模糊之上，决定背后内容透进来多少。
/// 取值参照 Raycast：黑底前面板本体跟背景几乎同色，彩色背景前能看到一点光晕。
/// 浅色偏高，浅色内容前面板要安静，浮在上面的三块玻璃才是层次的来源。
/// 深色实测（蓝色壁纸前，hudWindow 材质本身在深色下已偏实）：0.82 等于实心、
/// 0.70 只剩一丝、0.60 能看到背后光晕而面板仍是深的、0.50 就太透。
private let PANEL_LIGHT_TINT_ALPHA: CGFloat = 0.70
private let PANEL_DARK_TINT_ALPHA: CGFloat = 0.60

/// 染色层底色 = windowBackgroundColor 朝黑压一档，两种外观都要压、系数不同。
/// 浅色：windowBackgroundColor 本身接近白，面板叠在浅色内容前会整个发白。
/// 深色：windowBackgroundColor 停在中灰（约 #323232），浮起元素（tab 滑块、底栏
/// 胶囊）跟它拉不开明度差；0.4 压到 #1e1e1e，叠在黑底模糊上落到 Raycast 那种
/// #1c1c1e 的沉黑。
private let PANEL_LIGHT_DARKEN: CGFloat = 0.05
private let PANEL_DARK_DARKEN: CGFloat = 0.40

/// 面板四周 1px 细线。投影是自己画的散射（见 DiffuseShadow），没有系统投影那圈接触线，
/// 轮廓要自己勾：深色白线、浅色黑线，都压得很淡。
private let PANEL_DARK_BORDER_ALPHA: CGFloat = 0.12
private let PANEL_LIGHT_BORDER_ALPHA: CGFloat = 0.25


/// Below this width the preview pane is hidden and the list fills the full width.
let QUICK_PANEL_PREVIEW_BREAKPOINT: CGFloat = 620

/// Observable state shared between QuickPanelWindowController (AppKit) and
/// QuickPanelView (SwiftUI). The controller updates `width` on NSWindow resize;
/// SwiftUI re-renders the layout reactively.
@MainActor
final class QuickPanelLayoutState: ObservableObject {
    @Published var width: CGFloat
    /// 这次显示用的形态；show() 时按设置写入，关闭期间改设置下次显示才生效
    @Published var presentation: QuickPanelPresentation = .window
    /// 贴边条贴在哪条边，决定预览朝哪个方向展开
    @Published var shelfDock: ShelfPlacement.Dock = .bottom
    init(width: CGFloat) { self.width = width }
    var historyWidth: CGFloat { shouldShowPreview ? (width * 0.44).rounded() : width }
    var shouldShowPreview: Bool { width >= QUICK_PANEL_PREVIEW_BREAKPOINT }
    var isShelf: Bool { presentation == .shelf }
}
private let TOP_INSET_RATIO: CGFloat = 0.15
private let SIZE_KEY = "quickPanelSize"
private let POSITION_KEY = "quickPanelPosition"
private let POSITION_SCREEN_KEY = "quickPanelPosition.screenID"

final class KeyablePanel: NSPanel {
    // SwiftUI completes a tap on mouse-up. A modifier can have been released by then.
    private var pressFlags: NSEvent.ModifierFlags = []

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { pressFlags = event.modifierFlags }
        super.sendEvent(event)
    }

    func takeClickModifiers() -> NSEvent.ModifierFlags {
        defer { pressFlags = [] }
        return pressFlags.union(NSApp.currentEvent?.modifierFlags ?? [])
    }

    override func orderOut(_ sender: Any?) {
        pressFlags = []
        super.orderOut(sender)
    }

    /// When true, the panel refuses to become key — used in pinned mode so the search
    /// field's FocusState can't drag keyboard focus back to the panel while the user
    /// types in another app.
    var refuseKey = false

    override var canBecomeKey: Bool { !refuseKey }
    override var canBecomeMain: Bool { !refuseKey }

    /// 贴边条入场时窗口从屏幕外滑进来。有标题栏的窗口默认会被系统拉回屏幕内（顶边
    /// 不能越过菜单栏），从顶部滑入时会被卡在菜单栏下沿，所以贴边条形态下放开。
    var allowsOffscreenFrame = false

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        allowsOffscreenFrame ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    // borderless + titled 混合 styleMask 下系统不强制 minSize，手动 clamp
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var clamped = frameRect
        clamped.size.width = max(clamped.size.width, minSize.width)
        clamped.size.height = max(clamped.size.height, minSize.height)
        super.setFrame(clamped, display: flag)
    }
}

/// 面板染色层：铺在 behindWindow 模糊之上、内容之下，把面板底色拉向
/// windowBackgroundColor，使其跟随外观而非背后内容。
/// 走 updateLayer 而不是一次性写 layer.backgroundColor —— CGColor 是解析过的静态
/// 颜色，不会自己跟随深浅色切换，直接设一次会把面板永久留在切换前的底色上。
class PanelTintView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let base = NSColor.windowBackgroundColor
            let darken = isDark ? PANEL_DARK_DARKEN : PANEL_LIGHT_DARKEN
            let alpha = isDark ? PANEL_DARK_TINT_ALPHA : PANEL_LIGHT_TINT_ALPHA
            let tuned = base.blended(withFraction: darken, of: .black) ?? base
            layer?.backgroundColor = tuned.withAlphaComponent(alpha).cgColor
        }
    }
}

/// 面板容器：负责圆角裁切和四周的 1px 细线。细线挂在容器自己的 layer 上，CALayer 的
/// border 画在所有 sublayer 之上，所以它压在模糊、染色和内容的外沿。同样走
/// updateLayer 跟随深浅色，理由见 PanelTintView。
class PanelHostView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let border: NSColor = isDark
                ? .white.withAlphaComponent(PANEL_DARK_BORDER_ALPHA)
                : .black.withAlphaComponent(PANEL_LIGHT_BORDER_ALPHA)
            layer?.borderColor = border.cgColor
        }
    }
}

/// Transparent view that absorbs titlebar clicks so they become background drags
private class DragOnlyView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        // Don't call super — prevent system titlebar drag handling
        window?.performDrag(with: event)
    }
}

@MainActor
final class QuickPanelWindowController {
    static let shared = QuickPanelWindowController()

    private(set) var panel: NSPanel?
    /// 只画投影的透明子窗口，垫在面板下面，随面板移动；尺寸变了要 syncShadow 重画。
    private var shadowPanel: NSPanel?
    /// ⌘K 菜单浮窗要挂成它的子窗口（跟随移动），所以需要对外暴露。
    var panelWindow: NSWindow? { panel }
    private var layoutState: QuickPanelLayoutState?
    private var clickOutsideMonitor: Any?
    private var deactivationObserver: Any?
    private var resignKeyObserver: Any?
    /// 置顶期间跟踪前台 App 切换，让粘贴目标跟随当前 App
    private var pinnedActivationObserver: Any?
    private var resizeObserver: Any?
    private(set) var previousApp: NSRunningApplication?
    /// 面板弹出瞬间，`previousApp` 的键盘焦点是否落在文本输入控件上。
    /// Finder 的「存到当前文件夹」分支据此让路：焦点在搜索框 / 重命名框里时，用户要的是
    /// 把内容粘进那个框，而不是在文件夹里生成一个 .txt / 图片文件。只看「目标 App 是不是
    /// Finder」会把这两种意图混为一谈——Finder 搜索框粘贴因此完全失效（只默默建了个文件）。
    private(set) var previousFocusIsTextInput = false
    private var isWarmedUp = false
    var isPinned = false {
        didSet {
            guard isPinned != oldValue else { return }
            (panel as? KeyablePanel)?.refuseKey = isPinned
            if isPinned {
                // Post notification so SwiftUI view clears FocusState before we resign key.
                NotificationCenter.default.post(name: .quickPanelPinnedResignKey, object: nil)
                // Hand key status to the previously-focused app so the user can type there.
                if panel?.isKeyWindow == true {
                    previousApp?.activate(options: [])
                }
                // 面板已让出焦点，local 监听器收不到键了；改用全局 ⌘1–9 支持连续快粘。
                HotkeyManager.shared.registerQuickPasteDigitHotkeys()
            } else {
                // 取消置顶：把 ⌘1–9 还给目标 App。
                HotkeyManager.shared.unregisterQuickPasteDigitHotkeys()
            }
        }
    }
    /// Losing key / the app going inactive / a click elsewhere don't close the panel while
    /// set — see `runModalAbovePanel`.
    var suppressDismiss = false

    /// Run a modal window opened from the panel (「新建分组」) with the panel kept open
    /// behind it: the window taking the keyboard would otherwise close the panel as a
    /// click elsewhere does. The keyboard goes back to the panel afterwards.
    ///
    /// The modal can't be raised above the panel: `runModal` puts it at `.modalPanel` (8)
    /// when the session starts, and the app's activation — which lands a moment later —
    /// puts it back there again (both measured), under the panel's `.statusBar` (25).
    /// So for the duration the panel and its shadow window step down below it instead.
    ///
    /// The panel also refuses key meanwhile: its search field's FocusState pulls key back
    /// to the panel as soon as focus moves inside the modal (same reason as pinned mode
    /// and the ⌘K card), and a modal session doesn't let the user click it back.
    func runModalAbovePanel<T>(_ body: () -> T) -> T {
        suppressDismiss = true
        let keyable = panel as? KeyablePanel
        let refusedKeyBefore = keyable?.refuseKey ?? false
        keyable?.refuseKey = true
        let windows = panel.map { [$0] + ($0.childWindows ?? []) } ?? []
        let levels = windows.map(\.level)
        for window in windows { window.level = .floating }
        let result = body()
        for (window, level) in zip(windows, levels) { window.level = level }
        keyable?.refuseKey = refusedKeyBefore
        if let panel, panel.isVisible {
            // Pinned: stays non-key, as it was
            if refusedKeyBefore { panel.orderFront(nil) } else { panel.makeKeyAndOrderFront(nil) }
        }
        // The panel's resign-key handling runs in a Task that may only get to run once
        // the modal loop has ended; keep the flag up until it has.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.suppressDismiss = false
        }
        return result
    }
    private var snapGuide: SnapGuideWindow?

    private var panelWidth: CGFloat {
        let saved = UserDefaults.standard.double(forKey: "\(SIZE_KEY).width")
        return saved > 0 ? max(saved, MIN_WIDTH) : DEFAULT_WIDTH
    }

    private var panelHeight: CGFloat {
        let saved = UserDefaults.standard.double(forKey: "\(SIZE_KEY).height")
        return saved > 0 ? max(saved, MIN_HEIGHT) : DEFAULT_HEIGHT
    }

    private var positionMode: QuickPanelPositionMode {
        let rawValue = UserDefaults.standard.string(forKey: QuickPanelPositionSettings.modeKey)
        return QuickPanelPositionMode(rawValue: rawValue ?? "") ?? .screenCenter
    }

    private var screenTarget: QuickPanelScreenTarget {
        let rawValue = UserDefaults.standard.string(forKey: QuickPanelPositionSettings.screenTargetKey)
        return QuickPanelScreenTarget(rawValue: rawValue ?? "") ?? .active
    }

    private var specifiedScreenID: String? {
        let value = UserDefaults.standard.string(forKey: QuickPanelPositionSettings.specifiedScreenIDKey)
        return value?.isEmpty == true ? nil : value
    }

    private var isLaunchAnimationEnabled: Bool {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { return false }
        guard UserDefaults.standard.object(forKey: QuickPanelSettings.launchAnimationEnabledKey) != nil else {
            return true
        }
        return UserDefaults.standard.bool(forKey: QuickPanelSettings.launchAnimationEnabledKey)
    }

    private init() {}

    /// Call once at app launch to pre-build the panel off-screen
    func warmUp(clipboardManager: ClipboardManager, modelContainer: ModelContainer) {
        guard !isWarmedUp else { return }
        let panel = buildPanel(clipboardManager: clipboardManager, modelContainer: modelContainer)
        panel.setFrameOrigin(NSPoint(x: -10000, y: -10000))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        panel.displayIfNeeded()

        // 把缩放动画的 anchor point 提前设好，show 时就不会再跳
        if let contentView = panel.contentView {
            contentView.wantsLayer = true
            let bounds = contentView.bounds
            contentView.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            contentView.layer?.position = CGPoint(x: bounds.midX, y: bounds.midY)
        }

        panel.orderOut(nil)
        self.panel = panel
        isWarmedUp = true
    }

    func show(clipboardManager: ClipboardManager, modelContainer: ModelContainer) {
        // 贴边条正在滑出：这 0.2 秒里的再次按键不处理，滑完再按即可
        if isSlidingOut { return }
        if let existing = panel, existing.isVisible {
            // 再次按开关热键 = 用户主动关闭，置顶时也要关
            dismiss(force: true, animated: true)
            return
        }

        previousApp = NSWorkspace.shared.frontmostApplication
        let presentation = QuickPanelSettings.presentation
        let shelfEdge = QuickPanelSettings.shelfEdge
        // 必须在下面 makeKey() 之前采样：抢了 key 之后读到的可能已是面板自己的焦点。
        // 光标位置只有贴边条「避开输入位置」用得上，其余情况不多发 AX 请求。
        let focus = CaretLocator.sample(previousApp, wantsCaret: presentation == .shelf && shelfEdge == .auto)
        previousFocusIsTextInput = focus.isTextInput

        if !isWarmedUp {
            warmUp(clipboardManager: clipboardManager, modelContainer: modelContainer)
        }

        guard let panel else { return }

        OptionKeyMonitor.shared.isOptionPressed = NSEvent.modifierFlags.contains(.option)
        applyPresentation(presentation, to: panel)
        let shelfDock: ShelfPlacement.Dock? = presentation == .shelf
            ? positionShelf(panel, edge: shelfEdge, focus: focus)
            : nil
        if shelfDock == nil { positionPanel(panel) }
        // 对子窗口 orderOut 会把它从父窗口上摘掉（dismiss 里就是这么收的），所以每次
        // 显示都要重新挂回去；不挂回去它就成了独立窗口，面板关了它还留着。
        if let shadowPanel {
            syncShadow(to: panel)
            if shadowPanel.parent == nil {
                panel.addChildWindow(shadowPanel, ordered: .below)
            }
        }

        let shouldAnimate = isLaunchAnimationEnabled
        // 入场只做淡入，不做缩放。之前面板内容有一个 0.995→1 的缩放：投影在另一个窗口
        // 里，两个窗口的 layer 动画各自向窗口服务器提交，差一帧边线和投影就错开成重影；
        // 投影不缩、只缩面板则边线从投影里「滑」出来。两个窗口都先在 alpha 0 时排好序，
        // 再在同一个动画组里一起淡入，顺序上的一帧差看不见。
        for layer in [panel.contentView?.layer, shadowPanel?.contentView?.layer].compactMap({ $0 }) {
            layer.removeAnimation(forKey: "showScale")
            layer.transform = CATransform3DIdentity
        }
        // 窗口形态淡入；贴边条全程不透明，靠滑动入场
        let startAlpha: CGFloat = shouldAnimate && shelfDock == nil ? 0 : 1
        panel.alphaValue = startAlpha
        shadowPanel?.alphaValue = startAlpha
        // 贴边条从所贴那条边的屏幕外面整条滑进来。投影是子窗口，跟着面板一起移动。
        let shelfTarget = panel.frame
        if shouldAnimate, let shelfDock {
            let screenFrame = NSScreen.screens.first { $0.frame.intersects(shelfTarget) }?.frame ?? shelfTarget
            let startY = shelfDock == .bottom
                ? screenFrame.minY - shelfTarget.height - Self.SHELF_SLIDE_OVERSHOOT
                : screenFrame.maxY + Self.SHELF_SLIDE_OVERSHOOT
            panel.setFrameOrigin(NSPoint(x: shelfTarget.minX, y: startY))
        }

        panel.orderFrontRegardless()
        panel.makeKey()
        shadowPanel?.order(.below, relativeTo: panel.windowNumber)

        if shouldAnimate {
            NSAnimationContext.runAnimationGroup { [shadowPanel] ctx in
                if shelfDock != nil {
                    // 先快后慢，像抽屉被推出来
                    ctx.duration = 0.32
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
                    panel.animator().setFrame(shelfTarget, display: true)
                } else {
                    ctx.duration = 0.1
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    panel.animator().alphaValue = 1
                    shadowPanel?.animator().alphaValue = 1
                }
            }
        }

        installClickOutsideMonitor()
        installDeactivationObserver()
        // 贴边条不能拖动，吸附参考线用不上
        if shelfDock == nil { installMoveObserver() }
        NotificationCenter.default.post(name: .quickPanelDidShow, object: nil)
        UsageTracker.pingIfNeeded(source: .quick)
    }

    /// 粘贴动作发生时重采一次目标 App 的焦点——**仅置顶模式**。
    ///
    /// 置顶时面板不持有 key，用户可以在目标 App 里自由移动焦点（比如在 Finder 里从文件
    /// 列表点进搜索框），而这**不会**发出任何系统通知，`show()` / App 激活时采的值就过期了。
    /// 非置顶时面板已抢走 key，此刻读到的是面板自己的焦点，只能沿用 `show()` 时的采样。
    func refreshTargetFocusIfPinned() {
        guard isPinned else { return }
        previousFocusIsTextInput = Self.focusIsTextInput(previousApp)
    }

    /// 采样目标 App 此刻的键盘焦点是不是文本输入控件。必须在面板 `makeKey()` **之前**调用。
    /// 无辅助功能权限、目标 App 不响应 AX、或焦点不在文本控件上时一律返回 false。
    private static func focusIsTextInput(_ app: NSRunningApplication?) -> Bool {
        CaretLocator.sample(app, wantsCaret: false).isTextInput
    }

    /// - Parameter force: 置顶时，粘贴/复制完成的收尾调用（`force == false`）不关闭面板，
    ///   让用户连续操作；只有用户主动关闭（Esc / 再次按开关热键 / 关闭按钮等）才传 `force: true`。
    /// 面板失去 key 的统一处理。两个入口：面板自己的 didResignKey，以及 ⌘K 卡片
    /// （它持有 key 期间面板拒绝成为 key）把 key 丢给了别的窗口。
    func handleResignKey() {
        guard !suppressDismiss else { return }
        // key 被自家 ⌘K 菜单拿走（玻璃只在 key 窗口里正常渲染），不是用户点了别处
        if let palette = CommandPalettePanel.shared.panelWindow, NSApp.keyWindow === palette {
            return
        }
        if isPinned {
            // When pinned and panel loses key (user clicked another app), release
            // the SwiftUI FocusState so it stops fighting to become key again.
            NotificationCenter.default.post(name: .quickPanelPinnedResignKey, object: nil)
            return
        }
        let isMouseDown = NSEvent.pressedMouseButtons != 0
        let mouseInPanel = panel?.frame.contains(NSEvent.mouseLocation) ?? false
        if isMouseDown, mouseInPanel { return }
        dismiss(animated: true)
    }

    private var paletteHoldsKey = false
    private var refuseKeyBeforePalette = false

    /// ⌘K 卡片持有 key 期间，主面板拒绝成为 key：点条目照样选中、卡片照样刷新，
    /// 但 key 不会在两个窗口之间来回跳（跳一次卡片的玻璃就要重新初始化一次，搜索框
    /// 焦点也会丢）。卡片收起时恢复原状并把 key 拿回来。
    /// 只在状态切换时存取：卡片每次打开 show() 会被调用两三次，重复保存会把
    /// 「拒绝」当成原值存下来，收起后主面板永远拿不到 key。
    func setPaletteHoldsKey(_ holds: Bool) {
        guard let panel = panel as? KeyablePanel, holds != paletteHoldsKey else { return }
        paletteHoldsKey = holds
        if holds {
            refuseKeyBeforePalette = panel.refuseKey
            panel.refuseKey = true
        } else {
            panel.refuseKey = refuseKeyBeforePalette
            if panel.isVisible, !panel.refuseKey { panel.makeKey() }
        }
    }

    /// - Parameter animated: 贴边条滑回所贴的那条边再消失。esc、再按一次快捷键、点外面 / 切走、
    ///   拖拽完成都用；粘贴路径（`dismissAndPaste`、粘贴并销毁）必须立刻消失，免得面板还在时就发出 ⌘V。
    func dismiss(force: Bool = false, animated: Bool = false) {
        // 已经在滑出：点外面会连着触发好几条关闭路径，后面的不再起新动画（新动画会打断旧的，
        // 旧动画的收尾立刻执行，条就半路突然消失）。不带动画的关闭（粘贴）照常立即执行
        if animated, isSlidingOut { return }
        if isPinned && !force { return }
        isPinned = false
        removeClickOutsideMonitor()
        removeDeactivationObserver()
        guard let panel else {
            HotkeyManager.shared.isQuickPanelVisible = false
            return
        }
        removeMoveObserver()
        snapGuide?.orderOut(nil)
        // 贴边条的位置每次现算，记下来会覆盖窗口形态的「记住上次位置」
        if presentation == .window { savePosition(panel) }
        // 命令面板是 SwiftUI `.popover`（NSPopover 子窗口）。下面 layoutSubtreeIfNeeded 会同步把
        // showCommandPalette=false 刷下去、触发 NSPopover.close() 的 ~200ms 关闭动画——粘贴瞬间完成、
        // 浮层还在淡出，就成了"先粘后关"。teardown 时先把子窗口无动画 orderOut，等会触发 close() 时
        // 已无可见内容可动画，浮层和面板一起干脆消失。
        // 面板已经不在屏幕上（粘贴后系统又补发一次失去焦点）就不必滑
        let slideOut = animated && panel.isVisible && presentation == .shelf && isLaunchAnimationEnabled
        for child in panel.childWindows ?? [] where !(slideOut && child === shadowPanel) {
            child.animationBehavior = .none
            child.orderOut(nil)
        }
        if slideOut {
            slideOutShelf(panel, restoreFocus: force)
            HotkeyManager.shared.isQuickPanelVisible = false
            return
        }
        // 投影窗口不在子窗口列表里时（上面的 orderOut 已把它摘掉、或 show 没走完）也要收。
        shadowPanel?.orderOut(nil)
        // 先通知视图清理状态（搜索文本、pill 等），强制 SwiftUI 完成一次重绘后再隐藏 panel；
        // 这样下次打开时首帧是干净状态，不会闪现上次的 `/` 建议浮层
        NotificationCenter.default.post(name: .quickPanelWillDismiss, object: nil)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        // 焦点交还只发生在用户主动关闭（Esc/热键，force=true）。点击外部时
        // （force=false）系统正在激活用户点的 App，我们再 activate(previousApp)
        // 会跟它抢前台——两个激活来回切就是「面板消失时闪来闪去」，且竞态赢了
        // 还会把焦点从用户点的 App 拉回旧 App。粘贴路径不依赖这里：
        // dismissAndPaste 自己 activate 目标 App。
        orderOutAvoidingKeyProposal(panel, restoreFocus: force)
        HotkeyManager.shared.isQuickPanelVisible = false
    }

    /// 贴边条主动关闭时滑回所贴的那条边。投影是子窗口，跟着一起走。
    /// 先拒绝成为 key、交还焦点，理由同 `orderOutAvoidingKeyProposal`；视图清理状态放到滑完以后，
    /// 不然滑出途中会看到搜索词、筛选被重置。
    private func slideOutShelf(_ panel: NSPanel, restoreFocus: Bool) {
        let keyable = panel as? KeyablePanel
        keyable?.refuseKey = true
        if restoreFocus { previousApp?.activate(options: []) }
        let start = panel.frame
        let dock = layoutState?.shelfDock ?? .bottom
        let screenFrame = NSScreen.screens.first { $0.frame.intersects(start) }?.frame ?? start
        var end = start
        end.origin.y = dock == .bottom
            ? screenFrame.minY - start.height - Self.SHELF_SLIDE_OVERSHOOT
            : screenFrame.maxY + Self.SHELF_SLIDE_OVERSHOOT
        isSlidingOut = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            // 先慢后快，像被收回边缘
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.5, 0, 0.75, 0)
            panel.animator().setFrame(end, display: true)
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                NotificationCenter.default.post(name: .quickPanelWillDismiss, object: nil)
                panel.contentView?.layoutSubtreeIfNeeded()
                panel.displayIfNeeded()
                panel.orderOut(nil)
                self.shadowPanel?.orderOut(nil)
                keyable?.refuseKey = self.isPinned
                self.isSlidingOut = false
            }
        })
    }

    /// 贴边条进编辑 / 拆分页面时临时长高到屏幕可用高度的 58%，退出时收回。
    /// 贴底时往上长（底边不动），贴顶时往下长（顶边不动）。
    func setShelfExpanded(_ expanded: Bool) {
        guard presentation == .shelf, let panel, panel.isVisible, !isSlidingOut, shelfRestingFrame != .zero,
              let screen = NSScreen.screens.first(where: { $0.frame.intersects(shelfRestingFrame) }) else { return }
        let height = expanded ? (screen.visibleFrame.height * 0.58).rounded() : ShelfPlacement.height
        // 以条摆好时的落点为准，不用 panel.frame：刚打开就按 ⌘E 时入场动画还没滑到位，
        // 按半路的位置算会让条停在屏幕外一截
        var frame = shelfRestingFrame
        if layoutState?.shelfDock == .top { frame.origin.y = shelfRestingFrame.maxY - height }
        frame.size.height = height
        guard frame != panel.frame else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
            panel.animator().setFrame(frame, display: true)
        }
    }

    /// macOS 26 (Tahoe) 的窗口协调器（NSWMWindowCoordinator）在 orderOut 一个**可成为
    /// key** 且仍持有 key 状态的窗口时，会跨进程向窗口服务器提议下一个 key 窗口并同步
    /// 等待回复；对非激活 App 的 nonactivating 面板，提议得不到应答，主线程干等约 0.4s
    /// 超时——Esc 关闭面板肉眼可见地卡住。行为探测（探针实测）发现：先把面板置为
    /// `refuseKey`（canBecomeKey=false）再 orderOut，协调器不再发起提议，orderOut 即刻
    /// 返回。`restoreFocus` 为 true（用户主动关闭）时顺带把焦点交还目标 App；点击
    /// 外部触发的 dismiss 传 false——mouseDown 全局监视器早于系统完成「点击激活目标
    /// App」，此刻面板往往仍是 key，这里再 activate(previousApp) 会跟系统抢前台。
    private func orderOutAvoidingKeyProposal(_ panel: NSPanel, restoreFocus: Bool) {
        guard panel.isKeyWindow, let keyable = panel as? KeyablePanel else {
            panel.orderOut(nil)
            return
        }
        keyable.refuseKey = true
        if restoreFocus {
            previousApp?.activate(options: [])
        }
        panel.orderOut(nil)
        // isPinned 在 dismiss 里已重置为 false；恢复可 makeKey 供下次 show 使用
        keyable.refuseKey = isPinned
    }

    func dismissAndPaste(_ item: ClipItem, clipboardManager: ClipboardManager, addNewLine: Bool = false) {
        let appToRestore = previousApp
        clipboardManager.writeToPasteboard(item, targetApp: appToRestore)
        SoundManager.playPaste()

        // 置顶连续快粘：保留面板、保留 previousApp、不更新 lastUsedAt（否则列表重排、⌘1–9 编号错位）。
        // 仍激活目标 App 再 ⌘V——面板有时仍是 key window，不激活会把 ⌘V 投给面板自己。
        if !isPinned {
            item.lastUsedAt = Date()
            if let context = item.modelContext {
                ClipItemStore.saveAndNotifyLastUsed(context)
            }
            dismiss()
            previousApp = nil
            previousFocusIsTextInput = false
        }

        // 延迟 orderOut 机制下 dismiss 返回时面板可能仍持有 key，立刻发合成 ⌘V 会落空
        // （1.7.12-beta.1 回归：升级后粘贴无效）。排到关闭落地后执行；置顶（未 dismiss）时立即执行。
        // ⌘V 用 postToPid 直投目标进程（见 simulatePaste），不依赖窗口服务器的键盘路由，
        // dismiss 一返回立即粘贴——零附加延迟。
        if let app = appToRestore {
            app.activate()
            clipboardManager.simulatePaste(forceNewLine: addNewLine, targetApp: app)
        }
    }

    var isVisible: Bool {
        panel?.isVisible ?? false
    }

    // MARK: - Panel Construction

    private func buildPanel(clipboardManager: ClipboardManager, modelContainer: ModelContainer) -> NSPanel {
        let initialWidth = panelWidth
        let state = QuickPanelLayoutState(width: initialWidth)
        self.layoutState = state

        let content = QuickPanelView()
            .environmentObject(clipboardManager)
            .environmentObject(state)
            .modelContainer(modelContainer)

        let hosting = NSHostingController(rootView: content.ignoresSafeArea())

        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.nonactivatingPanel, .titled, .borderless, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // .floating(3) 离 .normal(0) 太近：作为后台非激活面板，前台 App 的普通窗口会被系统
        // 抬到同层之上，把面板盖住（剪映导出框 level=0 仍遮住面板，issue #78）。提到 .statusBar(25)
        // 拉开层差，与项目内 Toast / Maccy / Clippy 命令面板的做法一致。
        panel.level = .statusBar
        // 跨 Space / 全屏跟随，否则全屏 App 下面板不出现。项目内 Toast / Relay 都设了，唯独这里漏。
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        // 投影由 shadowPanel 自绘（见 DiffuseShadow）：系统投影贴边那圈深色接触线在浅色
        // 外观下就是一道黑边。
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        Self.hideWindowButtons(of: panel)

        // Cover the titlebar with a draggable view so clicks there
        // go through isMovableByWindowBackground instead of system titlebar handling
        let titlebarCover = NSTitlebarAccessoryViewController()
        titlebarCover.layoutAttribute = .top
        let coverView = DragOnlyView(frame: NSRect(x: 0, y: 0, width: 0, height: 1))
        coverView.autoresizingMask = [.width]
        titlebarCover.view = coverView
        panel.addTitlebarAccessoryViewController(titlebarCover)

        let hostingView = hosting.view
        hostingView.translatesAutoresizingMaskIntoConstraints = false

        // 面板本体不用 NSGlassEffectView。3cdba6f / 6f9faaf 两版试过「对比层在下、玻璃
        // 在上」的分层，实测（2026-09-26，黑底 #151515 前）：对比层压到 #191919、alpha 0.5
        // 之后面板本体仍停在 #2b2b2b，玻璃材质自己有一道亮度下限，顶边还带一条 8px 的
        // 高光渐变；同一背景前 Raycast 面板是 #141415，跟背景几乎同色，全靠 1px 细线和
        // 阴影勾轮廓。所以本体退回 Raycast 同款三层：背后内容模糊 + 跟随外观的染色层 +
        // 1px 细线；浮在上面的标签栏、底栏胶囊、⌘K 卡片仍是玻璃，层次由它们提供。
        let panelFrame = NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
        let container = PanelHostView(frame: panelFrame)
        container.wantsLayer = true
        container.layer?.cornerRadius = PANEL_CORNER_RADIUS
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1

        let blur = NSVisualEffectView(frame: panelFrame)
        blur.material = .hudWindow
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.autoresizingMask = [.width, .height]
        container.addSubview(blur)

        let tint = PanelTintView(frame: panelFrame)
        tint.wantsLayer = true
        tint.autoresizingMask = [.width, .height]
        container.addSubview(tint)

        container.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: container.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        ])
        container.layoutSubtreeIfNeeded()

        panel.contentView = container
        panel.minSize = NSSize(width: MIN_WIDTH, height: MIN_HEIGHT)

        let shadowPanel = DiffuseShadow.makePanel(level: panel.level)
        panel.addChildWindow(shadowPanel, ordered: .below)
        self.shadowPanel = shadowPanel
        syncShadow(to: panel)

        // Save size when resized. warmUp runs once so registering here is safe;
        // we still track the token so a future rebuild path wouldn't duplicate writes.
        if let previous = resizeObserver {
            NotificationCenter.default.removeObserver(previous)
        }
        resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification,
            object: panel,
            queue: .main
        ) { [weak self, weak panel, weak state] _ in
            Task { @MainActor in
                guard let panel else { return }
                let size = panel.frame.size
                // 贴边条的尺寸是按屏幕现算的，存下来会把窗口形态的大小冲掉
                if self?.presentation == .window {
                    UserDefaults.standard.set(Double(size.width), forKey: "\(SIZE_KEY).width")
                    UserDefaults.standard.set(Double(size.height), forKey: "\(SIZE_KEY).height")
                }
                state?.width = size.width
                self?.syncShadow(to: panel)
            }
        }

        return panel
    }

    // MARK: - Presentation

    /// 贴边条入场起点比屏幕边缘再往外多出的距离，免得投影在动画开始那一帧就露出来
    private static let SHELF_SLIDE_OVERSHOOT: CGFloat = 24

    /// 这次显示用的形态
    private(set) var presentation: QuickPanelPresentation = .window
    /// 贴边条正在滑出（主动关闭的 0.2 秒动画）
    private var isSlidingOut = false
    /// 贴边条这次摆好的位置（入场动画的终点）
    private var shelfRestingFrame: CGRect = .zero

    /// 两种形态共用一个窗口：贴边条不能拖动、不能改大小；切回窗口形态时恢复保存的大小。
    /// Reuse the key panel. Reopening it here would change both the paste target and the search.
    func switchPresentation() {
        guard let panel, panel.isVisible, !isSlidingOut else { return }
        let next: QuickPanelPresentation = presentation == .window ? .shelf : .window
        if presentation == .window {
            savePosition(panel)
            removeMoveObserver()
        }
        UserDefaults.standard.set(next.rawValue, forKey: QuickPanelSettings.presentationKey)
        applyPresentation(next, to: panel)
        if next == .shelf {
            _ = positionShelf(panel, edge: QuickPanelSettings.shelfEdge, focus: .empty)
        } else {
            positionPanel(panel)
            installMoveObserver()
        }
        layoutState?.width = panel.frame.width
        syncShadow(to: panel)
    }

    private func applyPresentation(_ presentation: QuickPanelPresentation, to panel: NSPanel) {
        self.presentation = presentation
        layoutState?.presentation = presentation
        switch presentation {
        case .shelf:
            (panel as? KeyablePanel)?.allowsOffscreenFrame = true
            // 贴边条的顶栏整个落在（隐藏的）标题栏那一截里：标题栏会先截走点击，标签点不动，
            // 按住还能把整条拖走。藏起标题栏、禁止拖动窗口。
            titlebarContainer(of: panel)?.isHidden = true
            panel.isMovable = false
            panel.isMovableByWindowBackground = false
            panel.styleMask.remove(.resizable)
            // KeyablePanel.setFrame 会按 minSize 撑高，先放开到条的高度
            panel.minSize = NSSize(width: MIN_WIDTH, height: ShelfPlacement.height)
        case .window:
            (panel as? KeyablePanel)?.allowsOffscreenFrame = false
            titlebarContainer(of: panel)?.isHidden = false
            panel.isMovable = true
            panel.isMovableByWindowBackground = true
            panel.styleMask.insert(.resizable)
            // 改 styleMask 会让系统重建标题栏按钮，新建的红绿灯是显示状态，得重新藏一次
            Self.hideWindowButtons(of: panel)
            panel.minSize = NSSize(width: MIN_WIDTH, height: MIN_HEIGHT)
            // 上一次是贴边条时，窗口还是条的尺寸
            let saved = NSSize(width: panelWidth, height: panelHeight)
            if panel.frame.size != saved {
                panel.setFrame(NSRect(origin: panel.frame.origin, size: saved), display: false)
                syncShadow(to: panel)
            }
        }
    }

    /// 藏起红绿灯。styleMask 每改一次系统都会重建这三个按钮（默认显示），改完要再调一次。
    private static func hideWindowButtons(of panel: NSPanel) {
        for type: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(type)?.isHidden = true
        }
    }

    /// 标题栏那一层（红绿灯所在的容器）。按钮都藏着，但它照样接住落在窗口顶部那一截的点击。
    private func titlebarContainer(of panel: NSPanel) -> NSView? {
        panel.standardWindowButton(.closeButton)?.superview?.superview
    }

    /// 把贴边条放到所在屏幕的顶边或底边，返回贴的是哪条边。
    ///
    /// 屏幕和「贴底会不会挡住输入位置」都按「光标 → 输入框中心」判断；都读不到时用活动
    /// 窗口所在的屏幕，鼠标在这块屏幕上才拿鼠标位置判断，否则贴底。
    private func positionShelf(_ panel: NSPanel, edge: QuickPanelShelfEdge, focus: FocusSnapshot) -> ShelfPlacement.Dock {
        var anchor = focus.anchor
        var screen = anchor.flatMap { point in NSScreen.screens.first { $0.frame.contains(point) } }
        if screen == nil {
            screen = ActiveWindowLocator.activeScreen() ?? NSScreen.screenWithMouse ?? NSScreen.main ?? NSScreen.screens.first
            let mouse = NSEvent.mouseLocation
            anchor = screen?.frame.contains(mouse) == true ? mouse : nil
        }
        guard let screen else { return .bottom }
        let visible = screen.visibleFrame
        let dock = ShelfPlacement.dock(preference: edge, anchor: anchor, visibleFrame: visible)
        shelfRestingFrame = ShelfPlacement.frame(dock: dock, height: ShelfPlacement.height, visibleFrame: visible)
        panel.setFrame(shelfRestingFrame, display: false)
        syncShadow(to: panel)
        layoutState?.shelfDock = dock
        return dock
    }

    /// 让投影子窗口跟上面板的大小。位置由 child window 机制自动跟随，只有尺寸变了
    /// 才需要重画（散射范围按轮廓算，不能简单拉伸）。
    private func syncShadow(to panel: NSPanel) {
        guard let shadowPanel else { return }
        let frame = panel.frame.insetBy(dx: -DiffuseShadow.pad, dy: -DiffuseShadow.pad)
        if shadowPanel.contentView?.frame.size != frame.size {
            shadowPanel.contentView = DiffuseShadow.makeView(size: frame.size, cornerRadius: PANEL_CORNER_RADIUS, contactLineInDark: true)
        }
        shadowPanel.setFrame(frame, display: true)
    }

    private func positionPanel(_ panel: NSPanel) {
        switch positionMode {
        case .remembered:
            positionRemembered(panel)
        case .cursor:
            positionAtCursor(panel)
        case .menuBarIcon:
            positionAtMenuBarIcon(panel)
        case .windowCenter:
            positionAtWindowCenter(panel)
        case .screenCenter:
            positionAtScreenCenter(panel)
        }
    }

    /// Position panel on the screen where the mouse is, using saved relative offset if available.
    private func positionRemembered(_ panel: NSPanel) {
        let hasSaved = UserDefaults.standard.object(forKey: "\(POSITION_KEY).rx") != nil
        if hasSaved,
           let screen = rememberedScreen() ?? NSScreen.screenWithMouse ?? NSScreen.main ?? NSScreen.screens.first {
            let visibleFrame = screen.visibleFrame
            // Saved offset is relative to the screen's visible frame (0.0~1.0 ratio).
            // Clamp so the panel stays on-screen if the display shrunk or was swapped.
            let rx = UserDefaults.standard.double(forKey: "\(POSITION_KEY).rx")
            let ry = UserDefaults.standard.double(forKey: "\(POSITION_KEY).ry")
            let origin = CGPoint(
                x: visibleFrame.origin.x + rx * visibleFrame.width,
                y: visibleFrame.origin.y + ry * visibleFrame.height
            )
            setClampedOrigin(origin, for: panel, on: screen)
        } else {
            let screen = NSScreen.screenWithMouse ?? NSScreen.main ?? NSScreen.screens.first
            guard let screen else { return }
            centerOnScreen(panel, screen: screen)
        }
    }

    private func rememberedScreen() -> NSScreen? {
        let screenID = UserDefaults.standard.string(forKey: POSITION_SCREEN_KEY)
        return ScreenLocator.screen(for: screenID)
    }

    private func centerOnScreen(_ panel: NSPanel, screen: NSScreen) {
        let frame = screen.visibleFrame
        let x = frame.midX - panel.frame.width / 2
        let y = preferredUpperCenterY(screen: screen, panelHeight: panel.frame.height)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func centerOnScreenExact(_ panel: NSPanel, screen: NSScreen) {
        let frame = screen.visibleFrame
        let x = frame.midX - panel.frame.width / 2
        let y = frame.midY - panel.frame.height / 2
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    /// IME-style placement: anchor the panel to whichever corner of the cursor
    /// has the most room, so the panel never spills off-screen and never sits
    /// directly on top of where the user was just looking. Picks horizontal
    /// side (right vs left of cursor) and vertical side (below vs above)
    /// independently — the 4 combinations cover any cursor location.
    private func positionAtCursor(_ panel: NSPanel) {
        guard let screen = NSScreen.screenWithMouse ?? resolveTargetScreen() else { return }
        let mouse = NSEvent.mouseLocation
        let visibleFrame = screen.visibleFrame
        let panelSize = panel.frame.size
        let gap: CGFloat = 8

        // Cocoa coords: origin = bottom-left of screen, y grows upward.
        let spaceRight = visibleFrame.maxX - mouse.x
        let spaceLeft = mouse.x - visibleFrame.minX
        let placeRight = spaceRight >= panelSize.width + gap || spaceRight >= spaceLeft

        let spaceBelow = mouse.y - visibleFrame.minY
        let spaceAbove = visibleFrame.maxY - mouse.y
        let placeBelow = spaceBelow >= panelSize.height + gap || spaceBelow >= spaceAbove

        let originX = placeRight
            ? mouse.x + gap
            : mouse.x - gap - panelSize.width
        let originY = placeBelow
            ? mouse.y - gap - panelSize.height
            : mouse.y + gap

        setClampedOrigin(CGPoint(x: originX, y: originY), for: panel, on: screen)
    }

    private func positionAtMenuBarIcon(_ panel: NSPanel) {
        if let anchor = MenuBarIconLocator.iconFrame() {
            let origin = CGPoint(
                x: anchor.frame.midX - panel.frame.width / 2,
                y: anchor.frame.minY - panel.frame.height - 8
            )
            setClampedOrigin(origin, for: panel, on: anchor.screen)
            return
        }

        guard let screen = resolveTargetScreen() else { return }
        centerOnScreenExact(panel, screen: screen)
    }

    private func positionAtWindowCenter(_ panel: NSPanel) {
        if let frame = ActiveWindowLocator.focusedWindowFrame(),
           let screen = ScreenLocator.screen(for: frame) {
            let origin = CGPoint(
                x: frame.midX - panel.frame.width / 2,
                y: frame.midY - panel.frame.height / 2
            )
            setClampedOrigin(origin, for: panel, on: screen)
            return
        }

        guard let screen = resolveTargetScreen() else { return }
        centerOnScreenExact(panel, screen: screen)
    }

    private func positionAtScreenCenter(_ panel: NSPanel) {
        guard let screen = resolveTargetScreen() else { return }
        centerOnScreen(panel, screen: screen)
    }

    private func resolveTargetScreen() -> NSScreen? {
        switch screenTarget {
        case .active:
            ActiveWindowLocator.activeScreen()
        case .specified:
            ScreenLocator.screen(for: specifiedScreenID)
                ?? ActiveWindowLocator.activeScreen()
                ?? NSScreen.screenWithMouse
                ?? NSScreen.main
                ?? NSScreen.screens.first
        }
    }

    private func setClampedOrigin(_ origin: CGPoint, for panel: NSPanel, on screen: NSScreen) {
        let clamped = clampedOrigin(origin, panelSize: panel.frame.size, visibleFrame: screen.visibleFrame)
        panel.setFrameOrigin(clamped)
    }

    private func clampedOrigin(_ origin: CGPoint, panelSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - panelSize.width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - panelSize.height)
        return CGPoint(
            x: min(max(origin.x, visibleFrame.minX), maxX),
            y: min(max(origin.y, visibleFrame.minY), maxY)
        )
    }

    func resetPosition() {
        UserDefaults.standard.removeObject(forKey: "\(POSITION_KEY).rx")
        UserDefaults.standard.removeObject(forKey: "\(POSITION_KEY).ry")
        UserDefaults.standard.removeObject(forKey: POSITION_SCREEN_KEY)
        guard let panel, panel.isVisible, presentation == .window else { return }
        positionPanel(panel)
    }

    private func savePosition(_ panel: NSPanel) {
        // Save position as relative offset within the screen's visible frame
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(panel.frame) })
                ?? NSScreen.screenWithMouse else { return }
        let visibleFrame = screen.visibleFrame
        // Guard against transient 0-sized frames during display reconfiguration,
        // which would produce NaN and permanently break remembered-position mode.
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return }
        let rx = (panel.frame.origin.x - visibleFrame.origin.x) / visibleFrame.width
        let ry = (panel.frame.origin.y - visibleFrame.origin.y) / visibleFrame.height
        UserDefaults.standard.set(rx, forKey: "\(POSITION_KEY).rx")
        UserDefaults.standard.set(ry, forKey: "\(POSITION_KEY).ry")
        UserDefaults.standard.set(ScreenLocator.identifier(for: screen), forKey: POSITION_SCREEN_KEY)
    }

    private func installClickOutsideMonitor() {
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self else { return }
            if self.isPinned || self.suppressDismiss { return }
            if let panel = self.panel, panel.frame.contains(NSEvent.mouseLocation) { return }
            Task { @MainActor in
                self.dismiss(animated: true)
            }
        }
    }

    private func removeClickOutsideMonitor() {
        guard let monitor = clickOutsideMonitor else { return }
        NSEvent.removeMonitor(monitor)
        clickOutsideMonitor = nil
    }

    private func installDeactivationObserver() {
        // App resign active (e.g. Cmd+Tab when app was active)
        deactivationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isPinned, !self.suppressDismiss else { return }
                let isMouseDown = NSEvent.pressedMouseButtons != 0
                let mouseInPanel = self.panel?.frame.contains(NSEvent.mouseLocation) ?? false
                if isMouseDown, mouseInPanel { return }
                self.dismiss(animated: true)
            }
        }
        // Panel lost key (e.g. another window took focus, or Cmd+Tab)
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleResignKey()
            }
        }
        // 置顶悬浮时用户会在多个 App 间切换。粘贴目标 previousApp 原本只在 show() 时记录一次，
        // 切到 Word 后还停在打开面板时的 App（如微信）。这里跟踪前台 App 切换，把 previousApp
        // 实时更新成当前 App（排除 PasteMemo 自己），所有读 previousApp 的粘贴路径自动跟随。
        pinnedActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isPinned else { return }
                // 读 frontmostApplication（刚激活的就是它），避免把 Notification 捕获进
                // 主 actor 闭包触发数据竞争；也更"实时"。
                guard let app = NSWorkspace.shared.frontmostApplication,
                      app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
                self.previousApp = app
                // 置顶时面板已让出 key，这里读到的就是目标 App 自己的焦点。
                self.previousFocusIsTextInput = Self.focusIsTextInput(app)
                NotificationCenter.default.post(name: .quickPanelPasteTargetChanged, object: nil)
            }
        }
    }

    private func removeDeactivationObserver() {
        if let obs = deactivationObserver {
            NotificationCenter.default.removeObserver(obs)
            deactivationObserver = nil
        }
        if let obs = resignKeyObserver {
            NotificationCenter.default.removeObserver(obs)
            resignKeyObserver = nil
        }
        if let obs = pinnedActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            pinnedActivationObserver = nil
        }
    }

    // MARK: - Snap Guides

    private static let SNAP_THRESHOLD: CGFloat = 20
    private var snappedH = false
    private var snappedV = false
    private var moveObserver: Any?
    private var mouseUpMonitor: Any?
    private var globalMouseUpMonitor: Any?

    private func installMoveObserver() {
        moveObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWindowMove()
            }
        }
        let onMouseUp: () -> Void = { [weak self] in
            self?.snapGuide?.orderOut(nil)
            self?.snapToGuideIfNeeded()
            self?.snappedH = false
            self?.snappedV = false
            self?.panel?.makeKey()
        }
        mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
            onMouseUp()
            return event
        }
        globalMouseUpMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { _ in
            onMouseUp()
        }
    }

    private func removeMoveObserver() {
        if let obs = moveObserver { NotificationCenter.default.removeObserver(obs); moveObserver = nil }
        if let obs = mouseUpMonitor { NSEvent.removeMonitor(obs); mouseUpMonitor = nil }
        if let obs = globalMouseUpMonitor { NSEvent.removeMonitor(obs); globalMouseUpMonitor = nil }
    }

    private func recommendedTopY(screen: NSScreen, panelHeight: CGFloat) -> CGFloat {
        preferredUpperCenterY(screen: screen, panelHeight: panelHeight)
    }

    private func preferredUpperCenterY(screen: NSScreen, panelHeight: CGFloat) -> CGFloat {
        let visibleFrame = screen.visibleFrame
        let topInset = visibleFrame.height * TOP_INSET_RATIO
        return visibleFrame.maxY - topInset - panelHeight
    }

    private func handleWindowMove() {
        guard let panel, NSEvent.pressedMouseButtons & 1 != 0 else { return }
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(panel.frame) })
                ?? NSScreen.screenWithMouse else { return }

        let visibleFrame = screen.visibleFrame
        let panelFrame = panel.frame

        let hDist = abs(panelFrame.midX - visibleFrame.midX)
        let recTopY = recommendedTopY(screen: screen, panelHeight: panelFrame.height)
        let topDist = abs(panelFrame.origin.y - recTopY)
        let vCenterDist = abs(panelFrame.midY - visibleFrame.midY)
        let nearTop = topDist < vCenterDist

        let showH = hDist < Self.SNAP_THRESHOLD
        let showV = (nearTop ? topDist : vCenterDist) < Self.SNAP_THRESHOLD

        if showH, !snappedH { hapticFeedback(); snappedH = true }
        if !showH { snappedH = false }
        if showV, !snappedV { hapticFeedback(); snappedV = true }
        if !showV { snappedV = false }

        let guideTopY = visibleFrame.maxY - visibleFrame.height * TOP_INSET_RATIO
        updateSnapGuide(on: screen, horizontal: showH, verticalCenter: showV && !nearTop, recommendedTop: showV && nearTop, guideTopY: guideTopY)
    }

    private func snapToGuideIfNeeded() {
        guard let panel else { return }
        guard let screen = NSScreen.screens.first(where: { $0.visibleFrame.intersects(panel.frame) })
                ?? NSScreen.screenWithMouse else { return }

        let visibleFrame = screen.visibleFrame
        let panelFrame = panel.frame
        var origin = panelFrame.origin
        var didSnap = false

        if abs(panelFrame.midX - visibleFrame.midX) < Self.SNAP_THRESHOLD {
            origin.x = visibleFrame.midX - panelFrame.width / 2; didSnap = true
        }
        let recTopY = recommendedTopY(screen: screen, panelHeight: panelFrame.height)
        if abs(panelFrame.origin.y - recTopY) < Self.SNAP_THRESHOLD {
            origin.y = recTopY; didSnap = true
        } else if abs(panelFrame.midY - visibleFrame.midY) < Self.SNAP_THRESHOLD {
            origin.y = visibleFrame.midY - panelFrame.height / 2; didSnap = true
        }
        if didSnap { panel.setFrameOrigin(origin) }
    }

    private func hapticFeedback() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }

    private func updateSnapGuide(on screen: NSScreen, horizontal: Bool, verticalCenter: Bool, recommendedTop: Bool, guideTopY: CGFloat) {
        if horizontal || verticalCenter || recommendedTop {
            let guide = snapGuide ?? SnapGuideWindow(screen: screen)
            guide.update(screen: screen, showHorizontal: horizontal, showVerticalCenter: verticalCenter, showRecommendedTop: recommendedTop, recommendedTopY: guideTopY)
            guide.orderFront(nil)
            snapGuide = guide
        } else {
            snapGuide?.orderOut(nil)
        }
    }
}

// MARK: - Snap Guide Overlay Window

private class SnapGuideWindow: NSWindow {
    private let guideView = SnapGuideView()

    init(screen: NSScreen) {
        super.init(
            contentRect: screen.frame,
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        self.isReleasedWhenClosed = false
        self.isOpaque = false
        self.backgroundColor = .clear
        // 比面板高 1 层，保证拖动时对齐参考线显示在面板之上（面板已抬到 .statusBar，见 buildPanel）。
        self.level = .statusBar + 1
        self.ignoresMouseEvents = true
        self.hasShadow = false
        self.contentView = guideView
    }

    func update(screen: NSScreen, showHorizontal: Bool, showVerticalCenter: Bool, showRecommendedTop: Bool, recommendedTopY: CGFloat) {
        setFrame(screen.frame, display: false)
        guideView.showHorizontal = showHorizontal
        guideView.showVerticalCenter = showVerticalCenter
        guideView.showRecommendedTop = showRecommendedTop
        // Convert screen coordinate to view coordinate
        guideView.recommendedTopLocalY = recommendedTopY - screen.frame.origin.y
        guideView.needsDisplay = true
    }
}

private class SnapGuideView: NSView {
    var showHorizontal = false
    var showVerticalCenter = false
    var showRecommendedTop = false
    var recommendedTopLocalY: CGFloat = 0

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let color = NSColor.gray.withAlphaComponent(0.4).cgColor
        ctx.setStrokeColor(color)
        ctx.setLineWidth(1.5)
        ctx.setLineDash(phase: 0, lengths: [6, 4])

        if showHorizontal {
            ctx.move(to: CGPoint(x: bounds.midX, y: bounds.minY))
            ctx.addLine(to: CGPoint(x: bounds.midX, y: bounds.maxY))
            ctx.strokePath()
        }
        if showVerticalCenter {
            ctx.move(to: CGPoint(x: bounds.minX, y: bounds.midY))
            ctx.addLine(to: CGPoint(x: bounds.maxX, y: bounds.midY))
            ctx.strokePath()
        }
        if showRecommendedTop {
            ctx.move(to: CGPoint(x: bounds.minX, y: recommendedTopLocalY))
            ctx.addLine(to: CGPoint(x: bounds.maxX, y: recommendedTopLocalY))
            ctx.strokePath()
        }
    }
}

extension NSScreen {
    static var screenWithMouse: NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return screens.first { $0.frame.contains(mouseLocation) }
    }
}

// MARK: - ActionHost

extension QuickPanelWindowController: ActionHost {
    var source: ExecutionSource { .quickPanel }
    var targetApp: NSRunningApplication? { previousApp }
    func dismissPanel() { dismiss() }
}
