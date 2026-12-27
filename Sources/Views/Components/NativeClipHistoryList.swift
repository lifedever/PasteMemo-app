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
    /// 快捷面板那种薄玻璃浮层去掉滚动条槽轨，只留滑块。主窗口保持系统默认。
    var subsequentHeaderSpacing: CGFloat = 0
    var bottomClearance: CGFloat = 0
    var hidesScrollerTrack: Bool = false
    var showsShortcutNumbers = false
    var showsInlineSource = false

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        if bottomClearance > 0 {
            scrollView.automaticallyAdjustsContentInsets = false
            scrollView.contentInsets.bottom = bottomClearance
        }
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
        let adornmentsChanged = context.coordinator.parent.showsShortcutNumbers != showsShortcutNumbers
            || context.coordinator.parent.showsInlineSource != showsInlineSource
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
            if adornmentsChanged { context.coordinator.refreshVisibleRows() }
        }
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
            }
        }

        func teardown() {
            tableView?.delegate = nil
            tableView?.dataSource = nil
            tableView?.onBoundsChanged = nil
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
                return parent.headerRowHeight + (row == 0 ? 0 : parent.subsequentHeaderSpacing)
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
                return AnyView(self.parent.headerContent(group).padding(.top, row == 0 ? 0 : parent.subsequentHeaderSpacing))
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
            if parent.bottomClearance > 0, let scrollView {
                let clip = scrollView.contentView
                let bottom = tableView.rect(ofRow: row).maxY + parent.bottomClearance
                if bottom > clip.bounds.maxY {
                    clip.scroll(to: CGPoint(x: 0, y: bottom - clip.bounds.height))
                    scrollView.reflectScrolledClipView(clip)
                }
            }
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
            let maxY = max(0, tableView.bounds.height + parent.bottomClearance - visibleRect.height)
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
    private var observingClipView = false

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
