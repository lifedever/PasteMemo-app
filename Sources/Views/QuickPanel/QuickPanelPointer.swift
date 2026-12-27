import AppKit
import SwiftData
import SwiftUI

/// 列表、图片网格和贴边条都只在点按手势完成后调用。修饰键优先，拖动不算点按。
struct QuickPanelClicks {
    enum Action: Equatable {
        case select, toggle, extend, ignore
        case paste(respectAutoPaste: Bool)
    }

    private var lastTap: (id: PersistentIdentifier, time: TimeInterval)?

    mutating func action(for id: PersistentIdentifier, singleClick: Bool,
                         flags: NSEvent.ModifierFlags, picking: Bool = false, time: TimeInterval,
                         clickCount: Int) -> Action {
        let previous = lastTap
        lastTap = nil
        if flags.contains(.control) { return .ignore } // ⌃ 单击走右键菜单
        if flags.contains(.command) || (picking && !flags.contains(.shift)) {
            // The first click may uncheck the last item and exit selection.
            // Keep it for single-click duplicate suppression, never for double-click paste.
            if singleClick { lastTap = (id, time) }
            return .toggle
        }
        if flags.contains(.shift) { return .extend }

        if singleClick {
            // 置顶时面板不会消失，双击的第二下不能再贴一次。
            if clickCount == 2, previous?.id == id { return .ignore }
            lastTap = (id, time)
            return .paste(respectAutoPaste: false)
        }
        if let previous, previous.id == id, time - previous.time < 0.3 {
            return .paste(respectAutoPaste: true)
        }
        lastTap = (id, time)
        return .select
    }
}

/// The list, grid and shelf share the same selection and click history.
/// A checked item is different from the single row focused on opening.
struct PanelSelection {
    typealias ID = PersistentIdentifier
    var ids: Set<ID> = []
    var focus: ID?
    var anchor: ID?
    private var order: [ID] = []
    private var explicit = false
    private var clicks = QuickPanelClicks()

    var isPicking: Bool { explicit || ids.count > 1 }

    func ordered(in rows: [ID]) -> [ID] {
        let checked = order.filter(ids.contains)
        let seen = Set(checked)
        return checked + rows.filter { ids.contains($0) && !seen.contains($0) }
    }

    mutating func resetClicks() { clicks = QuickPanelClicks() }

    mutating func endPicking() {
        explicit = false
        order = []
    }

    mutating func select(_ id: ID) {
        endPicking()
        ids = [id]
        focus = id
        anchor = id
    }

    mutating func toolbar(order rows: [ID]) {
        if isPicking {
            if let id = focus ?? ids.first { select(id) } else { endPicking() }
        } else {
            explicit = true
            order = ordered(in: rows)
        }
    }

    mutating func space(order rows: [ID]) {
        guard let id = focus ?? ids.first else { return }
        if isPicking {
            toggle(id, rows: rows)
        } else {
            select(id)
            explicit = true
            order = [id]
        }
    }

    private mutating func toggle(_ id: ID, rows: [ID]) {
        order = ordered(in: rows)
        if ids.remove(id) != nil {
            order.removeAll { $0 == id }
            if anchor == id { anchor = order.first }
        } else {
            ids.insert(id)
            order.append(id)
            anchor = anchor ?? id
        }
        focus = id
        explicit = !ids.isEmpty
        if ids.isEmpty { select(id) }
    }

    mutating func extend(to id: ID, from start: ID, rows: [ID]) {
        guard let range = ClipHistorySelectionHelper.rangeSelection(
            orderedIDs: rows, anchorID: start, targetID: id
        ) else { select(id); return }
        ids = range
        anchor = start
        focus = id
        order = []
        explicit = ids.count > 1
    }

    mutating func tap(_ id: ID, flags: NSEvent.ModifierFlags, single: Bool,
                      time: TimeInterval, count: Int, order rows: @autoclosure () -> [ID]) -> QuickPanelClicks.Action {
        let action = clicks.action(for: id, singleClick: single, flags: flags, picking: isPicking,
                                   time: time, clickCount: count)
        switch action {
        case .ignore: break
        case .toggle: toggle(id, rows: rows())
        case .extend:
            let start = ClipHistorySelectionHelper.resolvedAnchor(
                existingAnchor: anchor, focusedID: focus == id ? nil : focus,
                fallbackSelectedID: ids.first, targetID: id)
            extend(to: id, from: start, rows: rows())
        case .paste, .select: select(id)
        }
        return action
    }
}

/// 面板只用一个事件监听。按窗口坐标查当前可见的条目，滚动停下后再查一次，
/// 不依赖 SwiftUI 是否给静止的鼠标补发 onHover，也不把键盘滚动当作鼠标操作。
@MainActor
final class QuickPanelPointer {
    private let targets = NSHashTable<Target>.weakObjects()
    private var monitor: Any?
    private var previouslyAcceptedMoves = false
    private var pendingScroll: Task<Void, Never>?
    private var lastLocation: CGPoint = .zero
    private var acceptsMomentum = false
    private var onHover: ((PersistentIdentifier) -> Void)?
    private weak var panel: NSWindow?

    func start(in window: NSWindow, onHover: @escaping (PersistentIdentifier) -> Void) {
        stop()
        panel = window
        self.onHover = onHover
        previouslyAcceptedMoves = window.acceptsMouseMovedEvents
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(
            matching: [.mouseMoved, .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self, event.window === self.panel else { return event }
            switch event.type {
            case .mouseMoved:
                self.moved(to: NSEvent.mouseLocation)
            case .scrollWheel:
                self.scrolled(momentum: !event.momentumPhase.isEmpty)
            default:
                self.reset()
            }
            return event
        }
    }

    func stop() {
        reset()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel?.acceptsMouseMovedEvents = previouslyAcceptedMoves
        panel = nil
        onHover = nil
    }

    /// 打开面板、键盘接管或按下鼠标时，丢弃尚未结束的惯性滚动。
    func reset(at location: CGPoint = NSEvent.mouseLocation) {
        pendingScroll?.cancel()
        pendingScroll = nil
        lastLocation = location
        acceptsMomentum = false
    }

    func moved(to location: CGPoint) {
        guard location != lastLocation else { return }
        lastLocation = location
        if pendingScroll == nil { preview(at: location) }
    }

    func scrolled(momentum: Bool, at location: CGPoint = NSEvent.mouseLocation) {
        guard !momentum || acceptsMomentum else { return }
        lastLocation = location
        acceptsMomentum = true
        pendingScroll?.cancel()
        pendingScroll = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard let self else { return }
            self.pendingScroll = nil
            self.preview(at: self.lastLocation)
        }
    }

    static func allowsHover(multiSelected: Bool, picking: Bool,
                            flags: NSEvent.ModifierFlags, pressedButtons: Int) -> Bool {
        !multiSelected && !picking && pressedButtons == 0 &&
            flags.isDisjoint(with: [.command, .shift, .control])
    }

    private func preview(at location: CGPoint) {
        guard let panel else { return }
        let point = panel.convertPoint(fromScreen: location)
        for view in targets.allObjects where view.window === panel {
            // SwiftUI 容器不裁剪子视图时，visibleRect 可能覆盖整个滚动区。
            let local = view.convert(point, from: nil)
            if view.bounds.contains(local), view.visibleRect.contains(local) {
                onHover?(view.id)
                return
            }
        }
    }

    /// 只提供位置，不拦截原来的点按、右键和拖拽。
    final class Target: NSView {
        var id: PersistentIdentifier

        init(id: PersistentIdentifier) {
            self.id = id
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    struct Region: NSViewRepresentable {
        let pointer: QuickPanelPointer
        let id: PersistentIdentifier

        func makeNSView(context: Context) -> Target {
            let view = Target(id: id)
            pointer.targets.add(view)
            return view
        }

        func updateNSView(_ view: Target, context: Context) { view.id = id }
    }
}

extension View {
    func quickPanelHover(_ id: PersistentIdentifier, pointer: QuickPanelPointer?) -> some View {
        background {
            if let pointer {
                QuickPanelPointer.Region(pointer: pointer, id: id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
