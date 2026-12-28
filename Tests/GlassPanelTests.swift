import SwiftUI
import Testing
@testable import PasteMemo

@MainActor
struct GlassPanelTests {
    @Test("标签间隙按相邻边缘分半，横扫越界仍选首尾")
    func tabHit() {
        let tabs: [(filter: String, frame: CGRect)] = [
            ("code", CGRect(x: 0, y: 0, width: 60, height: 31)),
            ("other", CGRect(x: 64, y: 0, width: 100, height: 31)),
            ("sms", CGRect(x: 168, y: 0, width: 60, height: 31))
        ]
        for (x, expected) in [(-10.0, "code"), (59, "code"), (60, "code"), (61.9, "code"),
                              (62, "other"), (63, "other"), (64, "other"), (163, "other"),
                              (165, "other"), (167, "sms"), (240, "sms")] {
            #expect(TabSliderMotion.hit(atX: CGFloat(x), in: tabs) == expected)
        }
        #expect(TabSliderMotion.hit(atX: 61, in: Array(tabs.prefix(1))) == "code")
        #expect(TabSliderMotion.hit(atX: 61, in: Array(tabs.prefix(0))) == nil)
    }

    @Test("浅色面板采用柔白边缘和透光底色，外观切换后恢复深色参数")
    func panelAppearance() throws {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 842, height: 594)
        final class Surface: PanelHostView {
            var highContrast = false
            override var increaseContrast: Bool { highContrast }
        }
        let surface = Surface(frame: bounds)
        let tint = PanelTintView(frame: bounds)
        surface.wantsLayer = true
        tint.wantsLayer = true
        surface.addSubview(tint)
        for (name, highContrast) in [(NSAppearance.Name.aqua, false), (.darkAqua, false),
                                     (.aqua, true), (.darkAqua, true), (.aqua, false)] {
            surface.highContrast = highContrast
            surface.appearance = NSAppearance(named: name)
            surface.updateLayer()
            tint.updateLayer()
            let edge = try #require(surface.layer?.borderColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) })
            let fill = try #require(tint.layer?.backgroundColor.flatMap { NSColor(cgColor: $0)?.usingColorSpace(.sRGB) })
            if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                #expect(fill.alphaComponent == 1)
            } else {
                #expect(abs(fill.alphaComponent - 0.60) < 0.01)
            }
            if name == .aqua && highContrast {
                #expect(edge.redComponent < 0.01 && abs(edge.alphaComponent - 0.25) < 0.01)
            } else if name == .aqua {
                #expect(fill.redComponent > 0.97 && fill.blueComponent > 0.96)
                #expect(edge.redComponent > 0.99 && abs(edge.alphaComponent - 0.65) < 0.01)
            } else {
                #expect(fill.redComponent < 0.25)
                #expect(edge.redComponent > 0.99 && abs(edge.alphaComponent - 0.12) < 0.01)
            }
        }
    }

    @Test("浅色历史选中行只用强调色渐变，末端保持可辨认")
    func lightSelection() throws {
        _ = NSApplication.shared
        for accent in SettingsAccent.allCases {
            let view = HistorySelection(selected: true)
                .frame(width: 320, height: 54)
                .background(Color.white)
                .environment(\.studioAccent, accent)
                .environment(\.colorScheme, .light)
            let host = NSHostingView(rootView: view)
            host.appearance = NSAppearance(named: .aqua)
            host.frame.size = NSSize(width: 320, height: 54)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let theme = try #require(NSColor(accent.color).usingColorSpace(.sRGB))
            for (x, amount) in [(0.06, 0.16), (0.94, 0.09)] {
                let pixel = try #require(rep.colorAt(x: Int(Double(rep.pixelsWide) * x), y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB))
                let expected = try #require(NSColor.white.usingColorSpace(.sRGB)?.blended(withFraction: amount, of: theme)?.usingColorSpace(.sRGB))
                let error = max(abs(pixel.redComponent - expected.redComponent),
                                abs(pixel.greenComponent - expected.greenComponent),
                                abs(pixel.blueComponent - expected.blueComponent))
                #expect(error < 0.025, "\(accent) x=\(x) \(pixel) vs \(expected)")
            }
        }
    }

    @Test("底栏悬停背景不露出胶囊四角，编辑和拆分保留键帽圆角")
    func footerHoverShape() {
        let hover = HoverHighlight(shape: PanelChrome.actionShape)
        let key = HoverHighlight()
        for width: CGFloat in [48, 69, 120] {
            let bounds = CGRect(x: 0, y: 0, width: width, height: 32)
            let path = hover.shape.path(in: bounds)
            for x in [4.0, width - 4] {
                for y: CGFloat in [4, 28] {
                    let point = CGPoint(x: x, y: y)
                    #expect(!path.contains(point))
                    #expect(key.shape.path(in: bounds).contains(point))
                }
            }
            #expect(path.contains(CGPoint(x: 2, y: 16)))
            #expect(path.contains(CGPoint(x: width - 2, y: 16)))
        }
    }

    @Test func panelHighlightColorsKeepNativeClearNeutral() {
        for accent in SettingsAccent.allCases where accent != .nativeClear {
            #expect(accent.panelHighlight(dark: false).tint == accent.color.opacity(0.10))
            #expect(accent.panelHighlight(dark: true).tint == accent.color.opacity(0.17))
            #expect(accent.panelHighlight(dark: false).base == accent.color.opacity(0.025))
            #expect(accent.panelHighlight(dark: true).base == accent.color.opacity(0.025))
            #expect(accent.legacyPanelHighlight == accent.color.opacity(0.075))
        }
        let clear = SettingsAccent.nativeClear
        #expect(clear.panelHighlight(dark: false).tint == Color.black.opacity(0.07))
        #expect(clear.panelHighlight(dark: true).tint == Color.white.opacity(0.14))
        #expect(clear.panelHighlight(dark: false).base == .clear)
        #expect(clear.panelHighlight(dark: true).base == .clear)
        #expect(clear.legacyPanelHighlight == clear.color.opacity(0.18))
    }

    @Test func tabSlideIsIndependentOfContentLayout() throws {
        let stage = TabSliderStage(frame: CGRect(x: 0, y: 0, width: 400, height: 31))
        let window = NSPanel(contentRect: stage.bounds, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = stage
        window.setFrameOrigin(NSPoint(x: -12000, y: -12000))
        defer { window.contentView = nil; window.close() }
        let driver = TabSliderDriver()
        driver.stage = stage
        let first = CGRect(x: 110, y: 0, width: 68, height: 31)
        let next = CGRect(x: 182, y: 0, width: 94, height: 31)
        stage.place(first, animated: true)
        let layer = try #require(stage.capsule.layer)
        #expect(layer.animationKeys()?.isEmpty != false)
        driver.select(next, reduced: false)
        // 还没有下一轮 SwiftUI 布局，左右键已经提交了动画。
        #expect(stage.capsule.frame == next)
        #expect(layer.animation(forKey: "tab.slide") is CASpringAnimation)
        stage.place(next, animated: true)
        #expect(layer.animation(forKey: "tab.slide") is CASpringAnimation)
        // 真正横扫时直接跟手，减少动态效果时直接落到目标。
        let drag = CGRect(x: 156, y: -3, width: 80, height: 37)
        stage.place(drag, animated: false)
        #expect(stage.capsule.frame == drag)
        #expect(layer.animation(forKey: "tab.slide") == nil)
        driver.select(first, reduced: true)
        #expect(stage.capsule.frame == first)
        #expect(layer.animation(forKey: "tab.slide") == nil)
    }

    @Test func tabClickSkipsPointerDetourAndDragTracksReturn() {
        // Third tab spans 168...248, center 208. A click at 176 must never target 176.
        let press = TabSliderMotion.dragPosition(start: 176, current: 176, previous: nil)
        #expect(press == nil)
        let moved = TabSliderMotion.dragPosition(start: 176, current: 138, previous: press)
        #expect(moved == 138)
        #expect(TabSliderMotion.dragPosition(start: 176, current: 176, previous: moved) == 176)
    }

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
    @Test("横长截图按比例收高，竖图和普通照片按可用空间适配")
    func imageStage() {
        let banner = ClipImageLayout(pixels: CGSize(width: 1582, height: 100))
        #expect(banner.height(width: 600, available: 450) == 116)
        let photo = ClipImageLayout(pixels: CGSize(width: 960, height: 526))
        #expect(photo.height(width: 480, available: 450) == 263)
        let tall = ClipImageLayout(pixels: CGSize(width: 100, height: 800))
        #expect(tall.height(width: 480, available: 287) == 287)
        #expect(tall.height(width: 270, available: 82) == 82)
    }

    @Test func geometry() {
        #expect(QuickClipRow.rowHeight(compact: true) == 47)
        #expect(QuickClipRow.rowHeight(compact: false) == 54)
        #expect(ShelfPlacement.height == 289)
        #expect(PANEL_CORNER_RADIUS == 27)
    }

    @Test("放大时空格、Esc、⌘O、⌘K 的去向一致，重复按键不穿透，保留系统复制")
    func zoomKeys() throws {
        func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], repeating: Bool = false) throws -> ClipZoomKey {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                                     windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                                     isARepeat: repeating, keyCode: code))
            return ClipZoomKey(event)
        }
        #expect(try key(49) == .close)
        #expect(try key(53) == .close)
        #expect(try key(31, .command) == .open)
        #expect(try key(40, .command) == .actions)
        #expect(try key(49, repeating: true) == .consume)
        #expect(try key(31, .command, repeating: true) == .consume)
        #expect(try key(40, .command, repeating: true) == .consume)
        #expect(try key(36) == .consume)
        #expect(try key(76) == .consume)
        #expect(try key(8, .command) == .passthrough)
        #expect(try key(49, .control) == .passthrough)
    }

    @Test func paletteGeometry() {
        let parent = CGRect(x: -1180, y: 98, width: 842, height: 594)
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 860)
        let size = CGSize(width: CommandPaletteContent.cardWidth, height: CommandPaletteContent.cardHeight)
        for top in [true, false] {
            let frame = CommandPalettePanel.actionFrame(size: size, parent: parent, screen: screen, toolbar: top)
            #expect(screen.contains(frame))
            #expect(frame.maxX == parent.maxX - (top ? 21 : 12))
            #expect(top ? frame.maxY == parent.maxY - 63 : frame.minY == parent.minY + 64)
        }
    }

    @Test("关闭快捷面板启动动画仍有菜单动效")
    func menuMotionIsIndependentOfWindowLaunch() {
        let defaults = UserDefaults.standard
        let key = QuickPanelSettings.launchAnimationEnabledKey
        let original = defaults.object(forKey: key)
        defer { defaults.set(original, forKey: key) }
        defaults.set(false, forKey: key)
        let menu = CommandPaletteContent(item: nil, isMultiSelected: false, onAction: { _ in },
                                         onDismiss: {}, host: .quick)
        #expect(!QuickPanelWindowController.shared.isLaunchAnimationEnabled)
        #expect(menu.animate)
    }

    @Test("菜单回弹超出静止边缘，透明宿主留出完整行程")
    func bounceIsNotClipped() throws {
        _ = NSApplication.shared
        let size = CGSize(width: CommandPaletteContent.cardWidth, height: CommandPaletteContent.cardHeight)
        let stage = PaletteStage(content: NSView(), size: size)
        let window = NSWindow(contentRect: stage.bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = stage
        defer { window.close() }
        let layer = try #require(stage.motionLayer)
        for down in [true, false] {
            let entry = CommandPalettePanel.motion(opening: true, down: down, size: size, pivot: down ? 0.94 : 0.68)
            stage.play(entry)
            let animation = try #require(layer.animation(forKey: "palette") as? CAKeyframeAnimation)
            let peak = try #require((animation.values as? [NSValue])?[1].caTransform3DValue)
            func scaledBounds(_ pose: CATransform3D) -> CGRect {
                CGRect(x: layer.frame.minX + pose.m41 + (1 - pose.m11) * size.width * layer.anchorPoint.x,
                       y: layer.frame.minY + pose.m42 + (1 - pose.m22) * size.height * layer.anchorPoint.y,
                       width: pose.m11 * size.width, height: pose.m22 * size.height)
            }
            let start = try #require((animation.values as? [NSValue])?.first?.caTransform3DValue)
            let origin = scaledBounds(start)
            let overshoot = down ? origin.maxY - layer.frame.maxY : layer.frame.minY - origin.minY
            #expect(abs(overshoot - 14) < 0.01)
            let rect = scaledBounds(peak)
            #expect(!layer.frame.contains(rect))
            #expect(stage.bounds.contains(rect))
            #expect(stage.containsCard(CGPoint(x: stage.bounds.midX, y: stage.bounds.midY)))
            #expect(!stage.containsCard(.zero))
            #expect(CATransform3DIsIdentity(layer.transform))
        }
    }

    @Test("菜单朝触发按钮收起，工具栏在上、操作胶囊在下")
    func paletteAnchor() throws {
        let size = CGSize(width: CommandPaletteContent.cardWidth, height: CommandPaletteContent.cardHeight)
        let stage = PaletteStage(content: NSView(), size: size)
        let layer = try #require(stage.motionLayer)
        let stageBounds = stage.convert(stage.bounds, to: nil)
        for down in [true, false] {
            for opening in [true, false] {
                let motion = CommandPalettePanel.motion(opening: opening, down: down, size: size)
                let values = try #require(motion.values as? [NSValue])
                let pose = try #require(opening ? values.first : values.last).caTransform3DValue
                let center = stage.convert(CGPoint(x: layer.frame.midX, y: layer.frame.midY + pose.m42), to: nil)
                #expect((center.y > stageBounds.midY) == down)
            }
        }
    }

    @Test func paletteMotion() throws {
        for down in [true, false] {
            let size = CGSize(width: CommandPaletteContent.cardWidth, height: CommandPaletteContent.cardHeight)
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
            #expect((end.caTransform3DValue.m42 > 0) == down)
        }
    }
}
