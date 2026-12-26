import SwiftUI
import AppKit
import SwiftData

enum NativeClipHistoryScrollAlignment {
    case nearest
    case center
}

enum ClipHistoryListBuilder {
    enum Row: Equatable {
        case header(TimeGroup)
        case item(PersistentIdentifier)
    }

    static func makeRows(from groups: [GroupedItem<ClipItem>]) -> [Row] {
        // 先把按时间分组的数据拍平成线性 header/item 序列，交给 NSTableView 做原生虚拟化。
        var rows: [Row] = []
        rows.reserveCapacity(groups.reduce(0) { $0 + $1.items.count + 1 })
        for group in groups {
            rows.append(.header(group.group))
            rows.append(contentsOf: group.items.map { .item($0.persistentModelID) })
        }
        return rows
    }

    static func rowIndexByItemID(rows: [Row]) -> [PersistentIdentifier: Int] {
        // 维护 itemID -> 行号映射，避免选中同步和程序化滚动时再次线性查找。
        var map: [PersistentIdentifier: Int] = [:]
        map.reserveCapacity(rows.count)
        for (index, row) in rows.enumerated() {
            if case .item(let id) = row {
                map[id] = index
            }
        }
        return map
    }
}

enum ClipHistorySelectionHelper {
    static func resolvedAnchor<ID>(
        existingAnchor: ID?,
        focusedID: ID?,
        fallbackSelectedID: ID?,
        targetID: ID
    ) -> ID {
        existingAnchor ?? focusedID ?? fallbackSelectedID ?? targetID
    }

    static func rangeSelection<ID: Hashable>(orderedIDs: [ID], anchorID: ID, targetID: ID) -> Set<ID>? {
        guard let anchorIndex = orderedIDs.firstIndex(of: anchorID),
              let targetIndex = orderedIDs.firstIndex(of: targetID) else {
            return nil
        }
        let range = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
        return Set(orderedIDs[range])
    }

    /// 选中 / 焦点变化后要重建哪些行。
    /// 选中集合变了就把新旧选中都算上，不能只取差集：快捷面板多选时选中行角上标着粘贴顺序号，
    /// 号码跟着整个选中集合变——从 1 条加到 2 条，原来那条要从没号变成 1；取消中间一条，
    /// 后面的号要往前挪。这些行自己的选中态没变，只取差集就刷不到。只重建可见行，代价有上限。
    static func rowsNeedingRefresh<ID: Hashable>(
        oldSelection: Set<ID>,
        newSelection: Set<ID>,
        oldFocus: ID?,
        newFocus: ID?,
        includeFocus: Bool
    ) -> Set<ID> {
        var affected = oldSelection == newSelection ? [] : oldSelection.union(newSelection)
        if includeFocus {
            if let oldFocus { affected.insert(oldFocus) }
            if let newFocus { affected.insert(newFocus) }
        }
        return affected
    }
}

enum ClipHistoryPaginationHelper {
    static func shouldResetPendingLoadMore(previousRowCount: Int, newRowCount: Int, canLoadMore: Bool) -> Bool {
        !canLoadMore || newRowCount != previousRowCount
    }

    static func shouldRequestLoadMore(
        totalRows: Int,
        lastVisibleRow: Int,
        pendingLoadMore: Bool,
        canLoadMore: Bool,
        threshold: Int = 8
    ) -> Bool {
        guard canLoadMore, !pendingLoadMore else { return false }
        return totalRows - lastVisibleRow <= threshold
    }
}

struct NativeClipHistoryList<RowContent: View, HeaderContent: View, PaletteContent: View>: NSViewRepresentable {
    let rows: [ClipHistoryListBuilder.Row]
    let rowIndexByItemID: [PersistentIdentifier: Int]
    let itemsByID: [PersistentIdentifier: ClipItem]
    let canLoadMore: Bool
    let selectedItemIDs: Set<PersistentIdentifier>
    let focusedItemID: PersistentIdentifier?
    let scrollTargetID: PersistentIdentifier?
    let showCommandPalette: Bool
    let allowMultipleSelection: Bool
    let scrollAlignment: NativeClipHistoryScrollAlignment
    let itemRowHeight: CGFloat
    let headerRowHeight: CGFloat
    let onItemTap: (PersistentIdentifier) -> Void
    let onItemRightClick: (PersistentIdentifier) -> Void
    let onCommandPaletteDismiss: () -> Void
    let onLoadMore: () -> Void
    let rowContent: (ClipItem, Bool) -> RowContent
    let headerContent: (TimeGroup) -> HeaderContent
    let contextMenu: (ClipItem) -> [NativeMenuItem]
    let commandPaletteContent: (ClipItem) -> PaletteContent
    /// 焦点行在**屏幕坐标系**中的 frame，外加列表自身的屏幕 frame，供调用方把
    /// 独立浮窗对齐到选中行。行由 NSTableView 绘制、滚动偏移只有 AppKit 侧知道；
    /// 用屏幕坐标是因为浮窗要能超出主面板边界，面板内坐标不够用。
    /// 可选：主窗口走 popover、不需要，传 nil 即可。
    var onFocusedRowFrame: ((_ rowOnScreen: CGRect, _ listOnScreen: CGRect) -> Void)? = nil
    /// 快捷面板那种薄玻璃浮层去掉滚动条槽轨，只留滑块。主窗口保持系统默认。
    var hidesScrollerTrack: Bool = false
    var showsShortcutNumbers = false

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        if hidesScrollerTrack {
            TracklessScroller.install(on: scrollView)
        }

        let tableView = NativeClipHistoryTableView()
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.gridStyleMask = []
        // Row content already owns the horizontal inset and vertical gap.
        tableView.style = .plain
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.focusRingType = .none
        tableView.allowsMultipleSelection = allowMultipleSelection
        tableView.allowsEmptySelection = true
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.usesAutomaticRowHeights = false
        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("NativeClipHistoryColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        scrollView.documentView = tableView
        context.coordinator.install(scrollView: scrollView, tableView: tableView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let shortcutsChanged = context.coordinator.parent.showsShortcutNumbers != showsShortcutNumbers
        context.coordinator.parent = self
        if hidesScrollerTrack {
            TracklessScroller.install(on: scrollView)
        }
        let structureChange = context.coordinator.applyRows(rows)
        context.coordinator.applyPaginationState(canLoadMore: canLoadMore)
        context.coordinator.applySelection(selectedItemIDs)
        context.coordinator.applyScrollTarget(scrollTargetID)
        context.coordinator.applyRowMetricsIfNeeded(structureChanged: structureChange != .none)
        switch structureChange {
        case .fullReload:
            // reloadData 已用最新 selection/focus 重建了所有 cell，但必须把
            // 「cell 当前渲染的是什么状态」的缓存也同步过来——漏了这步，切分类后
            // 新列表首条的选中高亮就永远不在后续差集刷新范围内，形成"焊死"的
            // 双高亮（v1.7.11 增量刷新优化引入，用户在压缩包分类实测撞到）。
            context.coordinator.syncRowStateCacheAfterFullRebuild()
        case .incremental, .none:
            // 增量插入/删除不重建既有 cell，选中态变化仍要按差集手动刷新。
            context.coordinator.updateVisibleRowsIfNeeded()
            if shortcutsChanged { context.coordinator.refreshVisibleRows() }
        }
        // 每轮都上报焦点行位置。只挂在「滚动」和「焦点变化」上不够：面板刚打开时
        // 焦点在初始化阶段就已定好，focusChanged 为 false，那条回调一次都不会跑，
        // 跟随浮层就会拿着 .zero 去定位、贴到列表顶部。
        context.coordinator.reportFocusedRowFrame()
    }

    static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: NativeClipHistoryList

        private weak var scrollView: NSScrollView?
        private weak var tableView: NativeClipHistoryTableView?
        private var lastAppliedRows: [ClipHistoryListBuilder.Row] = []
        private var pendingLoadMore = false
        private var lastScrolledTargetID: PersistentIdentifier?
        // 缓存上一次同步到 cell 的行级状态，避免每次 updateNSView 都重刷整个可见区。
        private var lastSelectedItemIDs: Set<PersistentIdentifier> = []
        private var lastFocusedItemID: PersistentIdentifier?
        private var lastShowCommandPalette = false
        private var quickPanelShowObserver: NSObjectProtocol?
        // 行高（紧凑 ↔ 舒适切换）记录，用来检测窗口跨过预览断点时是否需要动画过渡。
        private var lastItemRowHeight: CGFloat?
        private var lastHeaderRowHeight: CGFloat?

        init(parent: NativeClipHistoryList) {
            self.parent = parent
        }

        fileprivate func install(scrollView: NSScrollView, tableView: NativeClipHistoryTableView) {
            self.scrollView = scrollView
            self.tableView = tableView
            tableView.onBoundsChanged = { [weak self] in
                self?.maybeTriggerLoadMore()
                // 滚动时焦点行的屏幕位置在变，跟随浮层要同步挪
                self?.reportFocusedRowFrame()
            }
            tableView.onDidMoveToWindow = { [weak self] in
                self?.reportFocusedRowFrame()
            }
            // 面板显示后必须重新上报：viewDidMoveToWindow 那次跑在窗口还停在默认
            // (0,0) 的时候，warmUp 之后还要挪到离屏、show 时才落到最终位置，那份
            // 屏幕坐标早就过期了。不补这一次，跟随浮窗永远按开机那一刻的位置定位。
            if quickPanelShowObserver == nil {
                quickPanelShowObserver = NotificationCenter.default.addObserver(
                    forName: .quickPanelDidShow,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.reportFocusedRowFrame() }
                }
            }
        }

        /// 把焦点行和列表自身的屏幕坐标回传给调用方。行超出可见区时（滚动到看不见）
        /// 不上报，避免浮窗跑到列表外面去。
        func reportFocusedRowFrame() {
            guard let report = parent.onFocusedRowFrame,
                  let tableView, let scrollView,
                  let window = tableView.window else { return }

            // 优先用 NSTableView 自己的选中行：SwiftUI 传下来的 focusedItemID 会
            // 滞后于实际点击（探针实测点底部条目时它仍停在第 2 行），而
            // selectedRowIndexes 是 applySelection 同步过的真实状态。
            let row: Int
            if let last = tableView.selectedRowIndexes.last, last >= 0 {
                row = last
            } else if let focusedID = parent.focusedItemID,
                      let mapped = parent.rowIndexByItemID[focusedID] {
                row = mapped
            } else {
                return
            }
            guard row >= 0, row < tableView.numberOfRows else { return }

            let rowRect = tableView.rect(ofRow: row)
            // 行滚出可见区时保持上一次位置，不要把浮窗甩到列表外
            guard tableView.visibleRect.intersects(rowRect) else { return }

            report(
                window.convertToScreen(tableView.convert(rowRect, to: nil)),
                window.convertToScreen(scrollView.convert(scrollView.bounds, to: nil))
            )
        }

        func teardown() {
            tableView?.delegate = nil
            tableView?.dataSource = nil
            tableView?.onBoundsChanged = nil
            tableView?.onDidMoveToWindow = nil
            if let quickPanelShowObserver {
                NotificationCenter.default.removeObserver(quickPanelShowObserver)
                self.quickPanelShowObserver = nil
            }
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            parent.rows.count
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            guard row < parent.rows.count else { return false }
            if case .item = parent.rows[row] {
                return true
            }
            return false
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row < parent.rows.count else { return 0 }
            switch parent.rows[row] {
            case .header:
                return parent.headerRowHeight
            case .item:
                return parent.itemRowHeight
            }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard row < parent.rows.count else { return nil }

            let container = NativeClipHistoryRowContainerView()
            let hostingView = NSHostingView(rootView: makeRowView(for: row))
            hostingView.translatesAutoresizingMaskIntoConstraints = false
            container.host(hostingView)
            return container
        }

        enum StructureChange {
            case none
            /// 尾部增量插入/删除：既有 cell 未重建，行级状态仍需差集刷新
            case incremental
            /// 整表 reloadData：所有 cell 已按最新 parent 状态重建
            case fullReload
        }

        @discardableResult
        func applyRows(_ rows: [ClipHistoryListBuilder.Row]) -> StructureChange {
            guard let tableView else {
                lastAppliedRows = rows
                return .none
            }

            let previousRows = lastAppliedRows
            let previousCount = previousRows.count
            let newCount = rows.count
            guard rows != previousRows else { return .none }

            lastAppliedRows = rows
            let change: StructureChange

            // 尾部分页是这里最常见的更新形态，优先走增量插入/删除，避免整表 reload。
            if newCount > previousCount,
               previousCount > 0,
               rows.starts(with: previousRows) {
                let inserted = IndexSet(integersIn: previousCount..<newCount)
                tableView.beginUpdates()
                tableView.insertRows(at: inserted, withAnimation: [])
                tableView.endUpdates()
                change = .incremental
            } else if previousCount > newCount,
                      previousCount > 0,
                      Array(previousRows.prefix(newCount)) == rows {
                let removed = IndexSet(integersIn: newCount..<previousCount)
                tableView.beginUpdates()
                tableView.removeRows(at: removed, withAnimation: [])
                tableView.endUpdates()
                change = .incremental
            } else {
                tableView.reloadData()
                change = .fullReload
            }

            if pendingLoadMore,
               ClipHistoryPaginationHelper.shouldResetPendingLoadMore(
                   previousRowCount: previousCount,
                   newRowCount: newCount,
                   canLoadMore: parent.canLoadMore
               ) {
                pendingLoadMore = false
            }

            // 等 NSTableView 这轮 insert/remove/reload 的 layout 落地后，
            // 再重新根据可见区判断要不要续页。applyRows 本身已在主线程，
            // 这里只是把 check 推到下一个 runloop tick。
            DispatchQueue.main.async { [weak self] in
                self?.maybeTriggerLoadMore()
            }
            return change
        }

        /// 整表 reloadData 后调用：cell 已按最新 parent 状态重建，把行级状态缓存
        /// 对齐到当前值，让后续差集刷新有正确的基准。
        func syncRowStateCacheAfterFullRebuild() {
            lastSelectedItemIDs = parent.selectedItemIDs
            lastFocusedItemID = parent.focusedItemID
            lastShowCommandPalette = parent.showCommandPalette
        }

        func applyPaginationState(canLoadMore: Bool) {
            if !canLoadMore {
                pendingLoadMore = false
            }
        }

        func applySelection(_ selectedItemIDs: Set<PersistentIdentifier>) {
            guard let tableView else { return }
            let rows = IndexSet(selectedItemIDs.compactMap { parent.rowIndexByItemID[$0] })
            // 这里只同步选中态，不顺带滚动，避免列表刷新时把用户视口强行拉走。
            guard tableView.selectedRowIndexes != rows else { return }
            tableView.selectRowIndexes(rows, byExtendingSelection: false)
        }

        func applyScrollTarget(_ scrollTargetID: PersistentIdentifier?) {
            guard tableView != nil else { return }
            guard let scrollTargetID,
                  let row = parent.rowIndexByItemID[scrollTargetID]
            else {
                lastScrolledTargetID = nil
                return
            }
            // 只有滚动目标真的变化时才触发程序化滚动，用来修复 quick panel 之前的“偶发回顶”。
            guard lastScrolledTargetID != scrollTargetID else { return }
            lastScrolledTargetID = scrollTargetID
            scrollToRow(row)
        }

        /// 只在 selection / focus / palette 之类影响 cell 渲染的行级状态真变了时才刷新，
        /// 避免搜索输入等高频 SwiftUI 更新都无谓地重建每个可见行的 rootView。
        /// 并且只重建状态真正变化的那几行：全量重建会让每次点选/方向键移动
        /// 都重新布局所有可见 cell 的 SwiftUI 树，CPU 瞬时打满。
        func updateVisibleRowsIfNeeded() {
            let selectionChanged = lastSelectedItemIDs != parent.selectedItemIDs
            let focusChanged = lastFocusedItemID != parent.focusedItemID
            let paletteChanged = lastShowCommandPalette != parent.showCommandPalette
            guard selectionChanged || focusChanged || paletteChanged else { return }

            let affected = ClipHistorySelectionHelper.rowsNeedingRefresh(
                oldSelection: lastSelectedItemIDs,
                newSelection: parent.selectedItemIDs,
                oldFocus: lastFocusedItemID,
                newFocus: parent.focusedItemID,
                includeFocus: focusChanged || paletteChanged
            )

            lastSelectedItemIDs = parent.selectedItemIDs
            lastFocusedItemID = parent.focusedItemID
            lastShowCommandPalette = parent.showCommandPalette
            refreshVisibleRows(limitedTo: affected)
            if focusChanged { reportFocusedRowFrame() }
        }

        /// Detects a row-height change (the compact ↔ comfortable flip when the
        /// quick panel crosses the preview breakpoint). On a pure metrics change
        /// — no insert/remove/reload — it swaps visible rows to the new layout
        /// and animates every row to its new height so the transition glides
        /// instead of snapping. On a structural change the reload already applied
        /// the new heights, so we only record them.
        func applyRowMetricsIfNeeded(structureChanged: Bool) {
            let changed = lastItemRowHeight != parent.itemRowHeight
                || lastHeaderRowHeight != parent.headerRowHeight
            lastItemRowHeight = parent.itemRowHeight
            lastHeaderRowHeight = parent.headerRowHeight

            guard changed, !structureChanged, let tableView else { return }
            let allRows = IndexSet(integersIn: 0..<parent.rows.count)
            guard !allRows.isEmpty else { return }

            // 先把可见行换成紧凑/舒适的新布局，再让行高在动画里平滑过渡。
            refreshVisibleRows()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                tableView.noteHeightOfRows(withIndexesChanged: allRows)
            }
        }

        /// `limitedTo` 为 nil 时重建所有可见行（行高切换等全局变化）；
        /// 传集合时只重建命中的 item 行，header 行不受选中态影响、永远跳过。
        fileprivate func refreshVisibleRows(limitedTo itemIDs: Set<PersistentIdentifier>? = nil) {
            guard let tableView else { return }
            let visibleRange = tableView.rows(in: tableView.visibleRect)
            guard visibleRange.length > 0 else { return }
            let upper = visibleRange.location + visibleRange.length
            for row in visibleRange.location..<upper {
                guard row < parent.rows.count else { continue }
                if let itemIDs {
                    guard case .item(let id) = parent.rows[row], itemIDs.contains(id) else { continue }
                }
                guard let container = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? NativeClipHistoryRowContainerView,
                      let hostingView = container.hostedView
                else { continue }
                hostingView.rootView = makeRowView(for: row)
            }
        }

        private func makeRowView(for row: Int) -> AnyView {
            guard row < parent.rows.count else {
                return AnyView(EmptyView())
            }

            switch parent.rows[row] {
            case .header(let group):
                return AnyView(self.parent.headerContent(group))
            case .item(let id):
                guard let item = self.parent.itemsByID[id], !item.isDeleted else {
                    return AnyView(EmptyView())
                }
                return AnyView(
                    self.parent.rowContent(item, self.parent.selectedItemIDs.contains(id))
                        .contentShape(Rectangle())
                        .popover(
                            isPresented: Binding(
                                get: { [self] in
                                    self.parent.showCommandPalette &&
                                    self.parent.selectedItemIDs.contains(id) &&
                                    self.parent.focusedItemID == id
                                },
                                set: { [self] in
                                    if !$0 { self.parent.onCommandPaletteDismiss() }
                                }
                            ),
                            arrowEdge: .trailing
                        ) {
                            self.parent.commandPaletteContent(item)
                        }
                        .nativeContextMenuMonitor { [self] in
                            self.parent.contextMenu(item)
                        }
                        .onTapGesture { [self] in
                            self.parent.onItemTap(id)
                        }
                        .onRightClick { [self] in
                            self.parent.onItemRightClick(id)
                        }
                )
            }
        }

        private func maybeTriggerLoadMore() {
            guard let tableView else { return }
            guard parent.canLoadMore else {
                pendingLoadMore = false
                return
            }
            let visibleRows = tableView.rows(in: tableView.visibleRect)
            guard visibleRows.length > 0 else { return }
            let lastVisibleRow = visibleRows.location + visibleRows.length - 1
            guard ClipHistoryPaginationHelper.shouldRequestLoadMore(
                totalRows: parent.rows.count,
                lastVisibleRow: lastVisibleRow,
                pendingLoadMore: pendingLoadMore,
                canLoadMore: parent.canLoadMore
            ) else { return }
            // 接近底部时只触发一次分页，等本轮 rows 真正增长后再放开下一次触发。
            pendingLoadMore = true
            parent.onLoadMore()
        }

        private func scrollToRow(_ row: Int) {
            guard let tableView else { return }
            tableView.scrollRowToVisible(row)
            if row == 1, case .header = parent.rows[0], let scrollView {
                scrollView.contentView.scroll(to: .zero)
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }

            // 主界面保留原来接近 ScrollViewReader(anchor: .center) 的定位语义；
            // quick panel 则保持 nearest，只要可见即可，避免滚动感过重。
            guard parent.scrollAlignment == .center,
                  let scrollView
            else { return }

            let rowRect = tableView.rect(ofRow: row)
            guard !rowRect.isEmpty else { return }

            let clipView = scrollView.contentView
            let visibleRect = clipView.documentVisibleRect
            let maxY = max(0, tableView.bounds.height - visibleRect.height)
            let centeredY = rowRect.midY - (visibleRect.height / 2)
            let targetY = min(max(0, centeredY), maxY)
            guard abs(targetY - clipView.bounds.origin.y) > 1 else { return }

            clipView.animator().setBoundsOrigin(NSPoint(x: clipView.bounds.origin.x, y: targetY))
            scrollView.reflectScrolledClipView(clipView)
        }

    }
}

private final class NativeClipHistoryTableView: NSTableView {
    var onBoundsChanged: (@MainActor () -> Void)?
    /// 表格挂进窗口时回调。快捷面板是离屏 warmUp 构建的，那几轮 updateNSView 跑
    /// 在 window 还是 nil 的时候，任何依赖窗口/屏幕坐标的上报都拿不到值，之后又
    /// 未必还有 update 来补——所以这里补一次。
    var onDidMoveToWindow: (@MainActor () -> Void)?
    private var observingClipView = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        MainActor.assumeIsolated { onDidMoveToWindow?() }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let clipView = enclosingScrollView?.contentView, !observingClipView else { return }
        enclosingScrollView?.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(boundsDidChange),
            name: NSView.boundsDidChangeNotification,
            object: clipView
        )
        observingClipView = true
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func boundsDidChange(_ notification: Notification) {
        // boundsDidChange 通知已经在主线程，直接回调，不需要再 hop 一次 Task。
        MainActor.assumeIsolated { onBoundsChanged?() }
    }
}

private final class NativeClipHistoryRowContainerView: NSTableCellView {
    // 保留一个明确的引用，行级状态变化时可以直接写 rootView 更新内容，
    // 不用靠在 subviews 里试探 / 维护一份外部 dict。
    private(set) weak var hostedView: NSHostingView<AnyView>?

    func host(_ hostingView: NSHostingView<AnyView>) {
        subviews.forEach { $0.removeFromSuperview() }
        addSubview(hostingView)
        hostedView = hostingView
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}
