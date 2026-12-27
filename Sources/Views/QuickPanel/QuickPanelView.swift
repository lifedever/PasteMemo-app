import SwiftUI
import SwiftData
import Quartz

/// tabBar 的主过滤维度：所有模式共用 pinned/aiAgent/all；类型模式下追加 .type，分组模式下追加 .group
private enum QuickFilter: Equatable, Hashable {
    case all
    case pinned
    case aiAgent
    case sms
    case type(ClipContentType)
    case group(String)

    /// 序列化成可写入 @AppStorage 的字符串。`.type`/`.group` 用 `前缀:值` 形式。
    var symbol: String {
        switch self {
        case .all: "tray"
        case .pinned: "pin"
        case .aiAgent: "sparkles"
        case .sms: "message"
        case .type(let type): type.studioIcon
        case .group: "folder"
        }
    }

    var storageString: String {
        switch self {
        case .all: return "all"
        case .pinned: return "pinned"
        case .aiAgent: return "aiAgent"
        case .sms: return "sms"
        case .type(let t): return "type:\(t.rawValue)"
        case .group(let name): return "group:\(name)"
        }
    }

    /// 从 @AppStorage 字符串解析；无法识别返回 nil（调用方退回 `.all`）。
    /// 按**第一个**冒号切分，组名本身含冒号也安全。
    init?(storageString: String) {
        switch storageString {
        case "all": self = .all
        case "pinned": self = .pinned
        case "aiAgent": self = .aiAgent
        case "sms": self = .sms
        default:
            guard let colon = storageString.firstIndex(of: ":") else { return nil }
            let prefix = String(storageString[..<colon])
            let value = String(storageString[storageString.index(after: colon)...])
            switch prefix {
            case "type":
                guard let t = ClipContentType(rawValue: value) else { return nil }
                self = .type(t)
            case "group":
                guard !value.isEmpty else { return nil }
                self = .group(value)
            default:
                return nil
            }
        }
    }
}

/// `/` 下拉选择留下的次级过滤（以 pill 展示于搜索框）
private enum PillSelection: Equatable {
    case type(ClipContentType)
    case group(String)
    case app(String)
}

/// 操作菜单首屏展示七行，额外操作继续向下滚动。
private let PALETTE_WIDTH: CGFloat = 272

/// tabBar 这一排的本地坐标系名。拖拽切换要把手指位置和各标签的 frame 放在同一个
/// 空间里比较，用 `.local` 会随子视图变，用 `.global` 又会被窗口位置污染。
private let TAB_STRIP_COORD_SPACE = "quickPanelTabStrip"

/// 每个筛选标签在 tabBar 坐标系中的 frame，供拖拽命中测试用。
private struct TabFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [QuickFilter: CGRect] = [:]
    static func reduce(value: inout [QuickFilter: CGRect], nextValue: () -> [QuickFilter: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// 拖拽时纵向拉开多远算「手指移出了控件、这次取消」。UISegmentedControl 同款反悔手势；
/// 太小会让正常横拖的抖动误判成取消，太大则永远反悔不了。
private let TAB_DRAG_CANCEL_SLOP: CGFloat = 36

struct QuickPanelView: View {
    @AppStorage("settingsAccent") private var accent = SettingsAccent.orange
    @AppStorage(QuickPanelSettings.launchAnimationEnabledKey) private var animatePanel = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var activeInk: Color { accent.ink(dark: colorScheme == .dark) }
    @EnvironmentObject var clipboardManager: ClipboardManager
    @EnvironmentObject private var layoutState: QuickPanelLayoutState
    @Environment(\.modelContext) private var modelContext
    @State private var store = ClipItemStore()
    @State private var searchText = ""
    @State private var groupSuggestionIndex = -1
    /// Measured natural height of the `/` suggestion list. Drives a content-fitting,
    /// max-capped frame so a long match list scrolls instead of stretching the panel.
    /// Seeded at the cap so the first frame is already bounded (never grows the window).
    @State private var suggestionsContentHeight: CGFloat = 280
    @State private var pill: PillSelection?
    /// 刚打开面板的前几十毫秒内抑制建议浮层渲染，避免上次残留状态首帧闪现
    @State private var suggestionsArmed = false
    /// 用户是否主动按过 `/` 键。只有在 keyMonitor 的 case 44 里置 true，
    /// 避免 searchText 被任何其他路径写成 `/` 时弹出建议浮层。面板每次开/关都重置。
    @State private var userTypedSlash = false
    @State private var picks = PanelSelection()
    @State private var selectedFilter: QuickFilter = .all
    /// 各筛选标签在 tabBar 坐标系里的 frame，由子视图上报。滑块定位和拖拽命中都查它。
    @State private var tabFrames: [QuickFilter: CGRect] = [:]
    /// 拖拽中手指在 tabBar 坐标系里的 x。非 nil 即「正在拖」：滑块改为跟着这个值
    /// 连续定位（可以停在两个标签中间），同时鼓大一圈。
    ///
    /// 拖的过程**不写回 store**——切一次筛选要重查 + 整棵列表重建，横扫过五个标签
    /// 就是五次，所以跟 AppKit 的 NSSegmentedControl 一样：跟随只动视觉，松手才 commit。
    @State private var tabDragX: CGFloat?
    /// 按下时命中的标签。用来区分「原地点选中项」（= 取消筛选回到全部）和
    /// 「从别处拖过来落在它上面」（= 正常选中），后者不该被当成 toggle。
    @State private var tabDragOrigin: QuickFilter?
    /// 选中滑块的 tint 要按外观反向取：深色提亮、浅色压暗，才能从同为 .regular
    /// 的容器里分出来。
    @Environment(\.colorScheme) private var colorScheme
    @State private var keyMonitor: Any?
    @State private var previewReveal = PreviewReveal()
    @State private var flagsMonitor: Any?
    @FocusState private var isSearchFocused: Bool
    @State private var pointer = QuickPanelPointer()
    @State private var focusFromHover = false
    /// 输入法正在组字。此时拼音只存在于 field editor 的 marked text 里，SwiftUI 的
    /// `searchText` 还是空的，自定义 placeholder 会照常画出来、糊在拼音上。
    @State private var isIMEComposing = false
    @State private var showAllShortcuts = false
    @State private var showCommandPalette = false
    @State private var paletteFromToolbar = false
    @State private var targetApp: NSRunningApplication?
    @State private var isPanelPinned = false
    @State private var scrollResetToken = UUID()
    @State private var lastSeenFirstItemID: String?
    /// 面板本次显示后用户是否操作过（按键 / 点击）。剪贴板轮询捕获的新条目可能在
    /// 打开后一拍才到达并把列表重排——用户还没动过时选中应跟随新的第一条，
    /// 否则预览停留在旧首条、与列表顶部不一致（1.7.12-beta 用户实测反馈）。
    @State private var userInteractedSinceShow = false
    /// 瀑布流网格的两级焦点：false = 焦点在分类标签（←→ 切分类，↓ 进入网格）；
    /// true = 焦点在图片（←→↑↓ 四向移动，顶行按 ↑ 退回标签级）。
    /// 没有这层状态时，→ 移到「图片」分类的瞬间方向键就被网格吞掉，分类切换"卡死"。
    @State private var isGridFocused = false
    @State private var switchedPresentation = false
    @AppStorage(QuickPanelSettings.presentationKey) private var preferredLayout = QuickPanelPresentation.window
    @Namespace private var layoutIndicator
    /// 贴边条里按住 ⌘ 稍停，卡片底栏显示 ⌘1–9
    @State private var showsShortcutNumbers = false
    @State private var commandHoldTask: Task<Void, Never>?
    /// 贴边条的预览浮窗开着：朝屏幕中间的方向键打开，反方向或 esc 收起
    @State private var showsShelfPeek = false
    @State private var cachedGroupedItems: [GroupedItem<ClipItem>] = []
    @State private var cachedHistoryRows: [ClipHistoryListBuilder.Row] = []
    @State private var cachedHistoryRowIndexByID: [PersistentIdentifier: Int] = [:]
    @State private var cachedDisplayOrder: [ClipItem] = []
    @State private var cachedItemMap: [PersistentIdentifier: ClipItem] = [:]
    @State private var cachedIDSet: Set<PersistentIdentifier> = []
    @AppStorage("quickPanelAutoPaste") private var quickPanelAutoPaste = true
    @AppStorage(QuickPanelSettings.singleClickPasteKey) private var singleClickPaste = false
    @AppStorage(QuickPanelSettings.secondaryRowKey) private var quickPanelSecondaryRowRaw = QuickPanelSecondaryRow.types.rawValue
    @AppStorage(QuickPanelSettings.rememberLastFilterKey) private var rememberLastFilter = false
    @AppStorage(QuickPanelSettings.lastFilterKey) private var lastFilterStorage = "all"
    @AppStorage(QuickPanelSettings.tabOrderKey) private var tabOrderRaw = ""
    @AppStorage(QuickPanelSettings.imageLayoutKey) private var imageLayoutRaw = QuickPanelImageLayout.list.rawValue
    @AppStorage(QuickPanelSettings.hiddenTabTypesKey) private var hiddenTabTypesRaw = ""
    @AppStorage(QuickPanelSettings.imageGridDensityKey) private var imageGridDensityRaw = QuickPanelImageGridDensity.medium.rawValue
    @AppStorage(QuickPanelSettings.previewFontSizeKey) private var previewFontSizeStored = QuickPanelPreviewFontSize.defaultPoints
    /// 正在改文字的条目（⌘E / 右键 / ⌘K「编辑」进入）。非 nil 时搜索栏和列表换成编辑框，
    /// 按键监听只拦 Esc / ⌘↩ / ⌘S / ⌘W，其余全交给编辑框。读它一律走 `activeEditingItem`。
    @State private var editingItem: ClipItem?
    /// 拆分页（和编辑页同一类：占满面板、esc 回列表）。读它一律走 `activeSplitItem`。
    @State private var splittingItem: ClipItem?
    @State private var splitSession: SplitSession?
    @State private var editingContent = ""

    private var secondaryRow: QuickPanelSecondaryRow {
        QuickPanelSecondaryRow(rawValue: quickPanelSecondaryRowRaw) ?? .types
    }

    // MARK: - 图片瀑布流网格

    private var imageGridDensity: QuickPanelImageGridDensity {
        QuickPanelImageGridDensity(rawValue: imageGridDensityRaw) ?? .medium
    }

    /// 仅当：用户开了「瀑布流网格」+ 当前主筛选是「图片」类型 + 有内容时，才用网格替代列表。
    /// 其它任何筛选（全部 / 文本 / 链接 / 分组 …）一律保持原有列表。
    private var isImageGridActive: Bool {
        !layoutState.isShelf
            && QuickPanelImageLayout(rawValue: imageLayoutRaw) == .grid
            && selectedFilter == .type(.image)
            && !displayOrderItems.isEmpty
    }

    private static let imageGridSpacing: CGFloat = 13
    private static let imageGridHPad: CGFloat = 16

    /// 按面板当前宽度 + 密度目标列宽算出列数（拖宽面板会自动增减列）。
    /// 列分配只取决于列数，所以渲染（`QuickImageGridView`）与导航（`moveGrid`）传同一个值即可对齐。
    private var imageGridColumnCount: Int {
        let avail = max(1, layoutState.width - Self.imageGridHPad * 2)
        let target = imageGridDensity.targetColumnWidth
        return max(1, Int((avail + Self.imageGridSpacing) / (target + Self.imageGridSpacing)))
    }

    /// 实际列宽（列间拉伸撑满整宽）。渲染与导航必须共用同一个值，否则瀑布流打包
    /// 会因常量间距算出不同的列分配，光标与屏幕对不上。
    private var imageGridColumnWidth: CGFloat {
        let n = imageGridColumnCount
        let avail = max(1, layoutState.width - Self.imageGridHPad * 2)
        return (avail - Self.imageGridSpacing * CGFloat(n - 1)) / CGFloat(n)
    }

    private var filteredItems: [ClipItem] { store.items }

    private var validFilteredItems: [ClipItem] {
        filteredItems.filter { !$0.isDeleted && $0.modelContext != nil }
    }

    private var groupedItems: [GroupedItem<ClipItem>] { cachedGroupedItems }

    /// Flat list in display order (matches what user sees on screen)
    private var displayOrderItems: [ClipItem] { cachedDisplayOrder }

    private var defaultItem: ClipItem? {
        cachedDisplayOrder.first
    }

    private func selectDefaultHistoryItem() {
        focusFromHover = false
        picks.endPicking()
        if let id = cachedDisplayOrder.first?.persistentModelID {
            picks.ids = [id]
            picks.focus = id
            picks.anchor = id
        } else {
            picks.ids.removeAll()
            picks.focus = nil
            picks.anchor = nil
        }
    }

    private func rebuildGroupedItems() {
        // 原生列表会给每个 row 分配固定高度，先把已删除/脱离上下文的对象过滤掉，
        // 避免表格里出现可见空白占位行。
        cachedGroupedItems = groupItemsByTime(validFilteredItems, separatePinned: false)
        cachedHistoryRows = ClipHistoryListBuilder.makeRows(from: cachedGroupedItems)
        cachedHistoryRowIndexByID = ClipHistoryListBuilder.rowIndexByItemID(rows: cachedHistoryRows)
        cachedDisplayOrder = cachedGroupedItems.flatMap(\.items)
        cachedItemMap = Dictionary(cachedDisplayOrder.map { ($0.persistentModelID, $0) }, uniquingKeysWith: { _, last in last })
        cachedIDSet = Set(cachedItemMap.keys)
    }

    /// Single selected ID for backward compat
    private var selectedItemID: PersistentIdentifier? {
        picks.ids.first
    }

    private var isMultiSelected: Bool { picks.ids.count > 1 }

    private var currentItems: [ClipItem] {
        guard !store.items.isEmpty else { return [] }
        return orderedSelectionIDs
            .compactMap { cachedItemMap[$0] }
            .filter { !$0.isDeleted && $0.modelContext != nil }
    }

    /// 选中条目的粘贴顺序：先按勾选的先后，没记录到顺序的（Shift 连选、键盘扩选）按列表顺序排在后面
    private var orderedSelectionIDs: [PersistentIdentifier] {
        picks.ordered(in: displayOrderItems.map(\.persistentModelID))
    }

    /// 多选时某一条是第几个粘贴（从 1 开始）；单选时不显示序号
    private func pickNumber(for item: ClipItem) -> Int? {
        guard picks.isPicking else { return nil }
        return orderedSelectionIDs.firstIndex(of: item.persistentModelID).map { $0 + 1 }
    }

    private var currentItem: ClipItem? {
        guard !isMultiSelected else { return nil }
        // store.items is cleared by deleteAndNotify before deletion — this is the
        // only reliable signal; isDeleted is NOT safe on zombie SwiftData objects
        guard !store.items.isEmpty else { return nil }
        guard let id = picks.ids.first else { return defaultItem }
        guard let item = cachedItemMap[id], !item.isDeleted, item.modelContext != nil else { return nil }
        return item
    }

    private func refreshIMEComposing() {
        let composing = (NSApp.keyWindow?.firstResponder as? NSTextView)?.hasMarkedText() ?? false
        if composing != isIMEComposing { isIMEComposing = composing }
    }

    private func selectItem(_ id: PersistentIdentifier) {
        picks.select(id)
    }

    private func configurePointer() {
        picks.resetClicks()
        focusFromHover = false
        guard singleClickPaste, let window = QuickPanelWindowController.shared.panelWindow,
              window.isVisible else {
            pointer.stop()
            return
        }
        pointer.start(in: window, onHover: handleItemHover)
    }

    private func handleItemHover(_ id: PersistentIdentifier) {
        guard HotkeyManager.shared.isQuickPanelVisible, singleClickPaste, NSApp.modalWindow == nil,
              !isOnSecondaryPage, !showCommandPalette, !layoutState.overlayPreview, !isShowingSuggestions,
              QuickPanelPointer.allowsHover(multiSelected: isMultiSelected, picking: picks.isPicking,
                                            flags: NSEvent.modifierFlags, pressedButtons: NSEvent.pressedMouseButtons),
              cachedItemMap[id]?.isGone == false else { return }
        // 悬停不会把边缘露出半截的记录强行滚进来，也不抢搜索框的键盘焦点。
        if !userInteractedSinceShow { userInteractedSinceShow = true }
        if !focusFromHover { focusFromHover = true }
        if layoutState.isShelf, !showsShelfPeek { showsShelfPeek = true }
        if isImageGridActive, !isGridFocused { isGridFocused = true }
        guard picks.focus != id || !picks.ids.contains(id) else { return }
        selectItem(id)
    }

    private func handleItemClick(_ id: PersistentIdentifier) {
        // 编辑 / 拆分时列表藏在页面底下，万一有点击漏下去也不响应
        guard !isOnSecondaryPage, !layoutState.overlayPreview, cachedItemMap[id]?.isGone == false else { return }
        let event = NSApp.currentEvent
        let panel = QuickPanelWindowController.shared.panel as? KeyablePanel
        let flags = panel?.takeClickModifiers() ?? event?.modifierFlags ?? []
        let action = picks.tap(id, flags: flags, single: singleClickPaste,
                               time: Date.timeIntervalSinceReferenceDate,
                               count: event?.type == .leftMouseUp ? event?.clickCount ?? 1 : 1,
                               order: displayOrderItems.map(\.persistentModelID))
        guard action != .ignore else { return }
        userInteractedSinceShow = true
        focusFromHover = false
        // 鼠标点选图片 = 直接进入网格焦点级，后续方向键在图片间移动
        if isImageGridActive { isGridFocused = true }
        if case .paste(let respectAutoPaste) = action {
            handlePaste(respectAutoPaste: respectAutoPaste)
            return
        }
        isSearchFocused = true
    }

    private var panelContent: some View {
        ZStack(alignment: .top) {
        VStack(spacing: 0) {
            ZStack {
            // 编辑时列表只藏不拆：拆掉再建会丢滚动位置，退出编辑时列表从顶部重来、
            // 再只滚到「选中行刚好可见」，看着像条目跳了位置。
            VStack(spacing: 0) {
            if layoutState.isShelf {
                shelfHeader
                if filteredItems.isEmpty {
                    emptyStateView
                } else {
                    shelfStrip.modifier(DeckVisibility(menu: showCommandPalette))
                }
            } else {
            searchBar
            // 标签条排除背景拖拽：否则点分类标签时窗口跟着微拖「晃动」
            if shouldShowTabBar {
                NonDraggableArea { tabBar }
                    // Keep the AppKit host from sharing the list's flexible height.
                    .frame(height: 47)
            }
            if filteredItems.isEmpty {
                emptyStateView
            } else if isImageGridActive {
                // 「图片」筛选 + 开了瀑布流：全宽网格替代列表（无右侧预览，图片面积最大）。
                imageGridView.modifier(DeckVisibility(menu: showCommandPalette))
            } else {
                historyWithPreview.modifier(DeckVisibility(menu: showCommandPalette))
            }
            } // 窗口形态
            }
            .opacity(isOnSecondaryPage ? 0 : 1)
            .allowsHitTesting(!isOnSecondaryPage)
            .accessibilityHidden(isOnSecondaryPage)

            if let editing = activeEditingItem {
                VStack(spacing: 0) {
                    editHeader
                    editorBody(for: editing)
                }
            } else if activeSplitItem != nil, let session = splitSession {
                VStack(spacing: 0) {
                    PageHeader(symbol: "scissors", title: L10n.tr("action.split"))
                    SplitPageView(
                        session: session,
                        fontSize: QuickPanelPreviewFontSize.resolvedPoints(previewFontSizeStored)
                    )
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
                }
            }
            } // ZStack: list / editor
            if isOnSecondaryPage { floatingControls }
        }
        .overlay(alignment: .bottom) {
            if !isOnSecondaryPage { floatingControls }
        }
        .background(alignment: .topLeading) {
            RadialGradient(colors: [accent.color.opacity(0.055), .clear],
                           center: .topLeading, startRadius: 0, endRadius: 420)
                .allowsHitTesting(false)
        }
        .modifier(StudioEntrance(kind: .quickPanel, enabled: animatePanel,
                                     isShelf: layoutState.isShelf, switched: switchedPresentation,
                                     dock: layoutState.shelfDock))
        .frame(minWidth: layoutState.isShelf ? 0 : 360, minHeight: layoutState.isShelf ? 0 : 420)
        // Floating group suggestions overlay
        if isShowingSuggestions, !isOnSecondaryPage {
            VStack(spacing: 0) {
                // 浮层紧贴在搜索框下面，贴边条和窗口的输入框下沿不同
                Spacer().frame(height: 55)
                HStack {
                    groupSuggestions
                        .modifier(StudioEntrance(kind: .popup, elastic: true))
                        .padding(.vertical, 6)
                        .padding(.horizontal, 4)
                        .background(.regularMaterial)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08)))
                        .shadow(color: .black.opacity(0.12), radius: 10, y: 5)
                        .frame(maxWidth: 260)
                    Spacer()
                }
                .padding(.horizontal, layoutState.isShelf ? 12 : 16)
                Spacer()
            }
            .allowsHitTesting(true)
        }
        } // ZStack
        .blur(radius: layoutState.overlayPreview ? 10 : 0)
        .allowsHitTesting(!layoutState.overlayPreview)
        .accessibilityHidden(layoutState.overlayPreview)
        .overlay {
            if layoutState.overlayPreview, let item = currentItem {
                zoomCard(item)
            }
        }
        .environment(\.studioAccent, accent)
        .tint(accent.color)
    }

    private var interactivePanel: some View {
        panelContent
        .onChange(of: currentItem?.persistentModelID) {
            if layoutState.temporaryPreview { closeZoom() }
            if showCommandPalette { syncCommandPalettePanel() }
        }
        .onChange(of: showCommandPalette) {
            syncCommandPalettePanel()
            syncShelfPeek()
        }
        .onChange(of: preferredLayout) {
            if !isOnSecondaryPage {
                QuickPanelWindowController.shared.switchPresentation(to: preferredLayout)
            }
        }
        .onChange(of: layoutState.presentation) {
            layoutState.temporaryPreview = false
            showCommandPalette = false
            if !layoutState.isShelf { CommandPalettePanel.shared.shelfCard = .zero }
            showsShelfPeek = false
            showAllShortcuts = false
            isSearchFocused = true
        }
        .onChange(of: showsShelfPeek) { syncShelfPeek() }
        .onChange(of: picks.focus) { if showsShelfPeek { syncShelfPeek() } }
        .onChange(of: isOnSecondaryPage) {
            // 进编辑 / 拆分页面就收起预览：编辑完回到条上时不该自己再弹出来
            if isOnSecondaryPage { showsShelfPeek = false }
            // 贴边条进编辑 / 拆分页面时临时长高，退出时收回
            if layoutState.isShelf {
                QuickPanelWindowController.shared.setShelfExpanded(isOnSecondaryPage)
            }
            syncShelfPeek()
        }
        .onAppear {
            store.configure(modelContext: modelContext)
            rebuildGroupedItems()
            selectDefaultHistoryItem()
            lastSeenFirstItemID = store.queryFirstItemID()
            installKeyMonitor()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                isSearchFocused = true
            }
        }
        .onDisappear {
            pointer.stop()
            removeKeyMonitor()
            store.isActive = false
        }
        .onChange(of: singleClickPaste) {
            configurePointer()
            // 原生列表缓存已渲染的行，开关更改后让可见行也更新悬停区域。
            scrollResetToken = UUID()
        }
    }

    private var lifecyclePanel: some View {
        interactivePanel
        .onReceive(NotificationCenter.default.publisher(for: .quickPanelWillDismiss)) { _ in
            layoutState.temporaryPreview = false
            previewReveal.itemID = nil
            pointer.stop()
            commandHoldTask?.cancel()
            showsShortcutNumbers = false
            showAllShortcuts = false
            // isActive 必须在这里归位，不能只靠 onDisappear：面板隐藏走的是
            // orderOut，视图仍留在窗口层级里，onDisappear 不会触发。isActive
            // 悬在 true 会让隐藏期间的每次复制都同步跑全量 performRefresh
            // （20k 条实测每次 ~40-90ms），而设计上的惰性路径（标记
            // needsRefresh、下次打开时 refreshIfNeeded 消费）形同虚设。
            store.isActive = false
            showsShelfPeek = false
            ShelfPeekPanel.shared.hide()
            // 关闭前清空 "/" 触发的分组建议及相关状态，避免下次打开首帧闪现
            searchText = ""
            groupSuggestionIndex = -1
            pill = nil
            showCommandPalette = false
            suggestionsArmed = false
            userTypedSlash = false
            isIMEComposing = false
            // 编辑 / 拆分中被关掉（点外面 / ⌘W / 热键）= 放弃
            editingItem = nil
            editingContent = ""
            splittingItem = nil
            splitSession = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .quickPanelPinnedResignKey)) { _ in
            // Pinned + user clicked another app: release search focus so the text field
            // stops dragging key status back to the panel.
            isSearchFocused = false
        }
        .onReceive(NotificationCenter.default.publisher(for: .quickPanelPasteDigit)) { note in
            // 置顶时全局 ⌘1–9 命中：粘贴对应项，面板保持打开
            guard let index = note.userInfo?["index"] as? Int else { return }
            pasteDigitWhilePinned(index: index)
        }
        .onReceive(NotificationCenter.default.publisher(for: .quickPanelPasteTargetChanged)) { _ in
            // 置顶期间用户切到别的 App，刷新底部"粘贴到 X"（previousApp 已在控制器侧更新）
            targetApp = QuickPanelWindowController.shared.previousApp
        }
        .onReceive(NotificationCenter.default.publisher(for: .quickPanelDidShow)) { _ in
            configurePointer()
            showCommandPalette = false
            editingItem = nil
            editingContent = ""
            splittingItem = nil
            splitSession = nil
            searchText = ""
            pill = nil
            let restoredFilter = restoredFilterOnShow()
            selectedFilter = restoredFilter
            isPanelPinned = false
            suggestionsArmed = false
            userTypedSlash = false
            userInteractedSinceShow = false
            isGridFocused = false
            picks.endPicking()
            commandHoldTask?.cancel()
            showsShortcutNumbers = false
            showsShelfPeek = false
            // 拖拽切标签的途中被 Esc / 失焦关掉面板时手势收不到 onEnded，
            // 残留的拖拽位置会让下次打开滑块停在没被选中的标签上、还是鼓大的。
            tabDragX = nil
            tabDragOrigin = nil
            // 延后一小会儿再放开建议浮层，给 SwiftUI 一次 tick 把状态提交到渲染树，
            // 避免刚 orderFrontRegardless 时显示上一次的 `/` 建议面板。
            // 代价：打开 80ms 内如果立即输入 `/`，这一帧的建议不会渲染，
            // 下次 searchText 变动即会正常显示，实际几乎感知不到。
            store.isActive = true
            // Arming the `/` suggestion overlay and consuming any pending dirty flag both
            // need the UI state reset above to be committed first, otherwise a stale `/`
            // dropdown can flash through. Serialize them in one Task so refresh happens
            // strictly after arming.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                suggestionsArmed = true
                store.refreshIfNeeded()
            }
            let latestItemID = store.queryFirstItemID()
            if latestItemID != lastSeenFirstItemID {
                store.resetFilters()
            } else {
                store.updateQuery(searchText: .set(""), sourceApp: .set(nil), groupName: .set(nil))
            }
            lastSeenFirstItemID = latestItemID

            // 恢复上次的主筛选：同步写回 store，保证首帧即为正确列表（不闪“全部”）。
            // 此刻 pill 恒为 nil。`restoredFilterOnShow()` 已用缓存计数校验过维度/存在性；
            // 这里再用真实 totalCount 兜底关闭期间被删/清空的组或类型。
            if restoredFilter != .all {
                applyFilters(primary: restoredFilter, pill: nil)
                if store.totalCount == 0 {
                    selectedFilter = .all
                    applyFilters(primary: .all, pill: nil)
                }
            }

            rebuildGroupedItems()
            scrollResetToken = UUID()
            selectDefaultHistoryItem()
            targetApp = QuickPanelWindowController.shared.previousApp
            isSearchFocused = true
        }
    }

    var body: some View {
        lifecyclePanel
        // marked text 的变化不走 SwiftUI 绑定，只能听 field editor 自己的通知
        .onReceive(NotificationCenter.default.publisher(for: NSText.didChangeNotification)) { _ in
            refreshIMEComposing()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { _ in
            refreshIMEComposing()
        }
        .onChange(of: searchText) {
            // 组字确认后 searchText 才会拿到值，此时 marked text 已清，直接收状态；
            // 退格删空了则要回头问一次 field editor（可能又在组新的字）。
            if !searchText.isEmpty {
                isIMEComposing = false
            } else {
                refreshIMEComposing()
            }
            if pill != nil {
                // Pill is active — search text is just keyword within the pill's scope
                store.searchText = searchText
            } else if isSlashSubmenuMode {
                // The `/` submenu is in control (query selects a group/type/app), so
                // pause content search. When nothing matches — or the user pressed Esc
                // to leave the submenu — we fall through and search the `/`-prefixed
                // query literally (e.g. clips starting with "/advisor").
                store.searchText = ""
            } else {
                store.searchText = searchText
            }
            // Default-select the first suggestion row when typing `/`
            groupSuggestionIndex = totalSuggestionCount > 0 ? 0 : -1
        }
        .onChange(of: selectedFilter) {
            layoutState.temporaryPreview = false
            // 始终记录最近一次主筛选；恢复与否由 rememberLastFilter 在显示时决定。
            lastFilterStorage = selectedFilter.storageString
            // 切分类回到标签级焦点：←→ 继续切分类，↓ 才进入网格
            isGridFocused = false
            applyFiltersToStore()
            // 切分类 = 导航动作，一律选中新列表第一条（与打开面板时「列表顶部 = 预览」
            // 一致）。不能交给 onChange(of: store.items) 的兜底——它只在旧选中项从新列表
            // 消失时才重选，于是「全部 → 文本 → 全部」会把途中自动选中的文本条目带回
            // 「全部」，看起来选中随机跳到了第三行。store.applyFilters() 是同步的
            // （show 流程同一序列），这里 rebuild 后缓存即为新列表。
            rebuildGroupedItems()
            selectDefaultHistoryItem()
        }
        .onChange(of: pill) {
            applyFiltersToStore()
            // 同上：pill 筛选切换也是导航动作，选中新列表第一条。
            rebuildGroupedItems()
            selectDefaultHistoryItem()
        }
        .onChange(of: quickPanelSecondaryRowRaw) {
            // 切换 tabBar 维度时，相关过滤会失配，统一重置成干净状态
            selectedFilter = .all
            pill = nil
        }
        .onChange(of: store.items) {
            rebuildGroupedItems()
            // 面板可见但用户还没任何操作：这次数据刷新多半是打开一瞬间赶到的新剪贴
            // （轮询延迟跨过了 show），选中跟随新的第一条，保持「列表顶部 = 预览」。
            if HotkeyManager.shared.isQuickPanelVisible, !userInteractedSinceShow {
                selectDefaultHistoryItem()
                return
            }
            guard picks.ids.isEmpty || picks.ids.isDisjoint(with: cachedIDSet) else { return }
            let firstID = defaultItem?.persistentModelID
            if let firstID {
                picks.ids = [firstID]
                picks.anchor = firstID
            } else {
                picks.ids.removeAll()
                picks.anchor = nil
            }
            picks.focus = firstID
        }
        .localized()
    }

    // MARK: - Search

    private static let GROUP_SEARCH_PREFIX = "/"

    private enum SuggestionItem: Equatable {
        case group(name: String, icon: String, count: Int)
        case app(name: String, count: Int)
        case type(ClipContentType)

        static func == (lhs: SuggestionItem, rhs: SuggestionItem) -> Bool {
            switch (lhs, rhs) {
            case (.group(let a, _, _), .group(let b, _, _)): return a == b
            case (.app(let a, _), .app(let b, _)): return a == b
            case (.type(let a), .type(let b)): return a == b
            default: return false
            }
        }
    }

    /// Single source of truth for "the `/` submenu is driving the panel": the user
    /// typed `/`, no pill is active, and there's either a match or just a bare `/`.
    /// While true, content search is paused (the query selects a group/type/app);
    /// Esc exits this mode (see keyDown 53) by clearing `userTypedSlash`, which flips
    /// the panel back to a literal content search of the same query.
    private var isSlashSubmenuMode: Bool {
        guard userTypedSlash, pill == nil,
              searchText.hasPrefix(Self.GROUP_SEARCH_PREFIX) else { return false }
        return totalSuggestionCount > 0 || searchText == Self.GROUP_SEARCH_PREFIX
    }

    private var isShowingSuggestions: Bool {
        guard suggestionsArmed, isSlashSubmenuMode else { return false }
        return totalSuggestionCount > 0
    }

    /// `/` 建议里是否展示分组（tabBar 当前为类型时才展示）
    private var shouldSuggestGroups: Bool { secondaryRow == .types }
    /// `/` 建议里是否展示类型（tabBar 当前为分组时才展示）
    private var shouldSuggestTypes: Bool { secondaryRow == .groups }

    /// Cap each `/` suggestion section so the dropdown stays short — an unbounded
    /// match list (e.g. `/c` matching dozens of apps) both overflows visually and
    /// stretches the panel. Apps surface highest-count first; groups keep the
    /// user's sidebar drag order. Users narrow further by typing more.
    private static let SUGGESTION_SECTION_LIMIT = 8

    private var currentSuggestionGroups: [(name: String, icon: String, count: Int, preservesItems: Bool)] {
        guard shouldSuggestGroups else { return [] }
        guard searchText.hasPrefix(Self.GROUP_SEARCH_PREFIX) else { return [] }
        let query = String(searchText.dropFirst()).trimmingCharacters(in: .whitespaces).lowercased()
        // byGroup is already in ZSORTORDER (the sidebar's drag order) — keep it,
        // so the dropdown mirrors the main window exactly.
        let matches = store.sidebarCounts.byGroup
            .filter { group in
                guard group.count > 0 else { return false }
                return query.isEmpty || group.name.lowercased().contains(query)
            }
        return Array(matches.prefix(Self.SUGGESTION_SECTION_LIMIT))
    }

    private var currentSuggestionTypes: [ClipContentType] {
        guard shouldSuggestTypes else { return [] }
        guard searchText.hasPrefix(Self.GROUP_SEARCH_PREFIX) else { return [] }
        let query = String(searchText.dropFirst()).trimmingCharacters(in: .whitespaces).lowercased()
        let matches = availableContentTypes.filter { type in
            query.isEmpty || type.label.lowercased().contains(query)
        }
        return Array(matches.prefix(Self.SUGGESTION_SECTION_LIMIT))
    }

    private var currentSuggestionApps: [(name: String, count: Int)] {
        guard searchText.hasPrefix(Self.GROUP_SEARCH_PREFIX) else { return [] }
        let query = String(searchText.dropFirst()).trimmingCharacters(in: .whitespaces).lowercased()
        let apps = store.sourceApps
            .filter { !$0.isEmpty }
            .compactMap { name -> (name: String, count: Int)? in
                let count = store.sidebarCounts.byApp[name] ?? 0
                guard count > 0 else { return nil }
                guard query.isEmpty || name.lowercased().contains(query) else { return nil }
                return (name: name, count: count)
            }
            .sorted { $0.count > $1.count }
        let limit = query.isEmpty ? 5 : Self.SUGGESTION_SECTION_LIMIT
        return Array(apps.prefix(limit))
    }

    private var totalSuggestionCount: Int {
        currentSuggestionGroups.count + currentSuggestionTypes.count + currentSuggestionApps.count
    }

    /// Tallest the `/` suggestion dropdown is allowed to get; beyond this it scrolls.
    private static let suggestionsMaxHeight: CGFloat = 280

    /// 贴边条高 264 pt：浮层收在条里（顶栏下沿到条底留 8pt），放不下的在浮层里滚动
    private var suggestionsMaxHeight: CGFloat {
        guard layoutState.isShelf else { return Self.suggestionsMaxHeight }
        return ShelfPlacement.height - 42 - 8 - 12
    }

    @ViewBuilder
    private var groupSuggestions: some View {
        let groups = currentSuggestionGroups
        let types = currentSuggestionTypes
        let apps = currentSuggestionApps
        if !groups.isEmpty || !types.isEmpty || !apps.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        if !groups.isEmpty {
                            suggestionSectionHeader(L10n.tr("filter.groups"))
                            ForEach(Array(groups.enumerated()), id: \.element.name) { idx, group in
                                suggestionRow(
                                    icon: group.icon, name: group.name, count: group.count,
                                    isSelected: idx == groupSuggestionIndex
                                ) {
                                    selectSuggestion(.group(name: group.name, icon: group.icon, count: group.count))
                                }
                                .id(idx)
                            }
                        }
                        if !types.isEmpty {
                            if !groups.isEmpty { Divider().padding(.vertical, 2) }
                            suggestionSectionHeader(L10n.tr("filter.types"))
                            let offset = groups.count
                            ForEach(Array(types.enumerated()), id: \.element) { idx, type in
                                suggestionRow(
                                    icon: type.icon, name: type.label, count: store.sidebarCounts.byType[type] ?? 0,
                                    isSelected: (offset + idx) == groupSuggestionIndex
                                ) {
                                    selectSuggestion(.type(type))
                                }
                                .id(offset + idx)
                            }
                        }
                        if !apps.isEmpty {
                            if !groups.isEmpty || !types.isEmpty { Divider().padding(.vertical, 2) }
                            suggestionSectionHeader(L10n.tr("filter.apps"))
                            let offset = groups.count + types.count
                            ForEach(Array(apps.enumerated()), id: \.element.name) { idx, app in
                                suggestionRow(
                                    icon: "app.dashed", appName: app.name, name: app.name, count: app.count,
                                    isSelected: (offset + idx) == groupSuggestionIndex
                                ) {
                                    selectSuggestion(.app(name: app.name, count: app.count))
                                }
                                .id(offset + idx)
                            }
                        }
                    }
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: SuggestionsHeightKey.self, value: geo.size.height)
                        }
                    )
                }
                .hideScrollerTrack()
                .frame(height: min(suggestionsContentHeight, suggestionsMaxHeight))
                .onPreferenceChange(SuggestionsHeightKey.self) { suggestionsContentHeight = $0 }
                .onChange(of: groupSuggestionIndex) {
                    guard groupSuggestionIndex >= 0 else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(groupSuggestionIndex, anchor: .center)
                    }
                }
            }
        }
    }

    private func suggestionSectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 2)
    }

    private func suggestionRow(icon: String, appName: String? = nil, name: String, count: Int, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let appName, let nsIcon = appIcon(forBundleID: nil, name: appName) {
                    Image(nsImage: nsIcon)
                        .resizable()
                        .frame(width: 18, height: 18)
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 13))
                        .foregroundStyle(isSelected ? .white : .secondary)
                        .frame(width: 18)
                }
                Text(name)
                    .font(.system(size: 14))
                    .foregroundStyle(isSelected ? .white : .primary)
                Spacer()
                Text("\(count)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(isSelected ? .white : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        isSelected ? Color.white.opacity(0.2) : Color.primary.opacity(0.08),
                        in: Capsule()
                    )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(isSelected ? accent.color : Color.clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func selectSuggestion(_ item: SuggestionItem) {
        searchText = ""
        groupSuggestionIndex = -1
        switch item {
        case .group(let name, _, _):
            pill = .group(name)
        case .app(let name, _):
            pill = .app(name)
        case .type(let type):
            pill = .type(type)
        }
        store.searchText = ""
    }

    @ViewBuilder
    private func pillView(for pill: PillSelection) -> some View {
        HStack(spacing: 4) {
            switch pill {
            case .type(let t):
                Image(systemName: t.icon).font(.system(size: 10))
                Text(t.label).font(.system(size: 12))
            case .group(let name):
                let icon = store.sidebarCounts.byGroup.first { $0.name == name }?.icon ?? "folder"
                Image(systemName: icon).font(.system(size: 10))
                Text(name).font(.system(size: 12))
            case .app(let name):
                if let nsIcon = appIcon(forBundleID: nil, name: name) {
                    Image(nsImage: nsIcon).resizable().frame(width: 12, height: 12)
                } else {
                    Image(systemName: "app.dashed").font(.system(size: 10))
                }
                Text(name).font(.system(size: 12))
            }
            Button { self.pill = nil } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(accent.color, in: Capsule())
        .foregroundStyle(.white)
    }

    /// 将 selectedFilter + pill 合并写回到 store，两个维度正交共存
    private func applyFiltersToStore() {
        applyFilters(primary: selectedFilter, pill: pill)
    }

    /// 显示时恢复路径用：显式传 filter，避免读刚写入但尚未提交的 @State `selectedFilter`
    private func applyFilters(primary: QuickFilter, pill: PillSelection?) {
        store.pinnedOnly = false
        store.aiAgentOnly = false
        store.smsOnly = false
        store.filterType = nil
        store.groupName = nil
        store.sourceApp = nil

        switch primary {
        case .all: break
        case .pinned: store.pinnedOnly = true
        case .aiAgent: store.aiAgentOnly = true
        case .sms: store.smsOnly = true
        case .type(let t): store.filterType = t
        case .group(let name): store.groupName = name
        }

        switch pill {
        case nil: break
        case .type(let t): store.filterType = t
        case .group(let name): store.groupName = name
        case .app(let name): store.sourceApp = .named(name)
        }

        store.applyFilters()
        scrollResetToken = UUID()
    }

    /// 打开面板时计算要恢复的 tab 主筛选：开关关 → `.all`；开关开 → 解码并对当前上下文
    /// 校验（维度匹配、组/类型仍存在），任何不匹配都退回 `.all`。
    /// 用缓存的 sidebarCounts 校验（命中常见的"上次开/关之间数据没变"场景）；
    /// 若数据在关闭期间变了导致缓存过期，由调用方的 `totalCount == 0` 兜底再退回 `.all`。
    private func restoredFilterOnShow() -> QuickFilter {
        guard rememberLastFilter, let stored = QuickFilter(storageString: lastFilterStorage) else {
            return fallbackTabFilter
        }
        switch stored {
        case .all:
            return fallbackTabFilter
        case .pinned:
            return isTabVisible(.pinned) ? .pinned : fallbackTabFilter
        case .aiAgent:
            return store.sidebarCounts.aiAgent > 0 ? .aiAgent : fallbackTabFilter
        case .sms:
            return (isTabVisible(.sms) && store.sidebarCounts.sms > 0) ? .sms : fallbackTabFilter
        case .type(let t):
            return (secondaryRow == .types && availableContentTypes.contains(t)) ? .type(t) : fallbackTabFilter
        case .group(let name):
            return (secondaryRow == .groups && availableGroupsForTab.contains { $0.name == name }) ? .group(name) : fallbackTabFilter
        }
    }

    private var searchBar: some View {
        let fontSize: CGFloat = layoutState.width <= 430 ? 14 : layoutState.width < 620 ? 16 : 19
        return HStack(spacing: layoutState.width < 620 ? 5 : 13) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 18))
                .foregroundStyle(.tertiary)
                .frame(width: 23, height: 23)

            if let pill {
                pillView(for: pill)
                    .transition(.identity)
            }

            // placeholder 自己画，不交给 NSTextField：它有焦点时由 field editor 绘制、
            // 失焦后换回 cell 绘制，两者基线差约 1pt，⌘K 一失焦 placeholder 就往下挪一下。
            // SwiftUI Text 不随焦点换绘制器，位置固定。
            TextField("", text: $searchText)
                .accessibilityLabel(L10n.tr("quick.search"))
                .textFieldStyle(.plain)
                .font(.system(size: fontSize))
                .focused($isSearchFocused)
                .overlay(alignment: .leading) {
                    if searchText.isEmpty, !isIMEComposing {
                        Text(L10n.tr("settings.sample.search"))
                            .font(.system(size: fontSize))
                            .foregroundStyle(Color(nsColor: .placeholderTextColor))
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }
                }

            if !searchText.isEmpty || pill != nil {
                Button {
                    searchText = ""
                    pill = nil
                    if let id = defaultItem?.persistentModelID { picks.ids = [id] }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.quaternary)
                }
                .buttonStyle(.plain)
            }

            panelTools
        }
        .frame(height: 42)
        .padding(.leading, layoutState.width < 620 ? 13 : 24)
        .padding(.trailing, layoutState.width < 620 ? 13 : 21)
        .padding(.top, 16)
        .padding(.bottom, 8)
        // 避免 pill 出现/消失时输入框位置被 SwiftUI 默认动画插值造成的"抖动"
        .animation(nil, value: selectedFilter)
        .animation(nil, value: pill)
        .animation(nil, value: searchText.isEmpty)
    }

    // MARK: - Tabs

    /// 两种形态共用的分类标签胶囊。
    @available(macOS 26.0, *)
    private var tabCapsule: some View {
        Group {
            HStack(spacing: 4) {
                ForEach(filterItems, id: \.filter) { item in
                    tabLabel(item.label, filter: item.filter)
                        .id(item.filter)
                }
            }
            // 滑块必须在文字**下面**。曾经想学 iOS 26 tab bar「扫过时把底下
            // 文字透镜放大」，把它 overlay 到文字上——`.regular` 玻璃会模糊
            // 下方内容，结果是标签的字直接被糊没。iOS 那个效果是 UITabBar
            // 控件内部实现，`.glassEffect` 这个材质 API 给不了，别再试。
            // background 和 overlay 一样不参与布局，滑块鼓大不会撑开这一排。
            .background(alignment: .topLeading) { tabSlider }
            // 命中测试、滑块定位、手势坐标三者必须同一个原点，
            // 所以坐标系挂在 HStack 上（overlay 的 topLeading 也是这里）
            .coordinateSpace(name: TAB_STRIP_COORD_SPACE)
            .onPreferenceChange(TabFramesPreferenceKey.self) { tabFrames = $0 }
            .padding(3)
            // 标签之间的 2pt 缝隙、外圈 3pt padding 都要能接住手指，
            // 否则横扫过缝隙时滑块会闪断一帧。
            .contentShape(Rectangle())
            .gesture(tabDragGesture)
        }
    }

    @ViewBuilder
    private var tabBar: some View {
        // macOS 26 用 Liquid Glass 的自定义控件 API。注意：`.pickerStyle(.segmented)`
        // 在这里**不会**自动变成 Liquid Glass——系统只对它自己拥有的容器（toolbar /
        // sidebar / sheet）自动升级，而快捷面板是 borderless panel、没有 toolbar，
        // 内容区里的原生分段控件拿到的仍是老的扁平样式。
        if #available(macOS 26.0, *) {
            // Both hosts need horizontal overflow. In the shelf the search
            // field and action keys share this row with the categories.
            // ScrollViewReader + onChange：窄窗口下标签溢出时，无论切换来源
            // （Tab 键、方向键、鼠标点击、`/` 命令）都让选中标签滚入可见区。
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    tabCapsule
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, layoutState.isShelf ? 0 : 13)
                        .padding(.bottom, layoutState.isShelf ? 0 : 8)
                        .frame(minWidth: layoutState.isShelf ? nil : layoutState.width, alignment: .leading)
                }
                .onChange(of: selectedFilter) {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                        proxy.scrollTo(selectedFilter, anchor: nil)
                    }
                }
                .onAppear {
                    // 面板重开恢复上次筛选时，选中标签可能已在可视区外，进场先对齐一次
                    proxy.scrollTo(selectedFilter, anchor: nil)
                }
            }
        } else {
            LegacyPanelTabs(filterItems: filterItems, selectedFilter: $selectedFilter, isShelf: layoutState.isShelf)
        }
    }

    /// 文字该按选中样式画的那个标签。拖拽中跟着手指底下最近的标签走，平时等于真实筛选。
    /// 注意它是**离散**的（整格跳），只管字重和颜色；滑块位置是另一套连续量。
    private var highlightedTab: QuickFilter {
        if let x = tabDragX, let hit = tabHit(atX: x) { return hit }
        return selectedFilter
    }

    /// 单个筛选标签。这里只有文字——选中态那块玻璃是整排共用的一个滑块
    /// （`tabSlider`），不再挂在标签自己身上：挂在标签上的 `.glassEffect` 只能在
    /// 标签之间整格跳，做不到横扫时连续跟手。
    ///
    /// 字重随选中态变化是原本就有的效果，跨到滑块连续跟手之后才暴露出会带着整排
    /// 重排，所以下面用隐形副本把宽度钉死。
    ///
    /// 也不用 Button：点击和拖拽由整排共用的 `tabDragGesture` 一手包办。Button 自带
    /// 的手势在 SwiftUI 里优先级高于父级 `.gesture`，留着它会把
    /// `DragGesture(minimumDistance: 0)` 的 onChanged 吃掉，拖拽永远不触发。
    @ViewBuilder
    private func tabLabel(_ label: String, filter: QuickFilter) -> some View {
        let isActive = highlightedTab == filter
        HStack(spacing: 6) {
            StudioGlyph(symbol: filter.symbol, size: 14).frame(width: 15).accessibilityHidden(true)
            ZStack {
                Text(label).font(.system(size: 13, weight: .semibold)).hidden()
                Text(label).font(.system(size: 13, weight: isActive ? .semibold : .regular))
            }
        }
        .foregroundStyle(isActive ? activeInk : Color.primary.opacity(0.68))
        .lineLimit(1)
        .scaleEffect(!reduceMotion && tabDragOrigin == filter && isActive ? 0.955 : 1)
        .animation(reduceMotion ? nil : .timingCurve(0.18, 0.66, 0.24, 1.3, duration: 0.2), value: tabDragOrigin)
        .padding(.horizontal, 12)
        .frame(height: 31)
        // Text 的 padding 是透明的，不补这句边上一圈就是死区
        .contentShape(Rectangle())
        // 把自己的位置报给整排，滑块定位和拖拽命中都查这张表
        .background {
            GeometryReader { geo in
                Color.clear.preference(
                    key: TabFramesPreferenceKey.self,
                    value: [filter: geo.frame(in: .named(TAB_STRIP_COORD_SPACE))]
                )
            }
        }
        // 去掉 Button 后无障碍身份也跟着没了，手动补回按钮语义
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { commitTab(filter, wasOrigin: true) }
    }

    /// 选中滑块。整排只有这一块玻璃，位置/尺寸完全由状态算出来，
    /// 所以拖拽时能停在两个标签中间的任意位置，而不是整格跳。
    @available(macOS 26.0, *)
    @ViewBuilder
    private var tabSlider: some View {
        if let base = tabSliderBaseFrame {
            let dragging = tabDragX != nil && !reduceMotion
            let w = base.width * (dragging ? Self.tabSliderGrowX : 1)
            let h = base.height * (dragging ? Self.tabSliderGrowY : 1)
            Color.clear
                .frame(width: w, height: h)
                // tint 按外观反向取：容器和滑块同为 .regular，不加 tint 在深色下会被
                // 渲染成相近亮度、滑块直接消失在容器里。
                .glassEffect(.regular.tint(sliderTint).interactive(), in: .capsule)
                .background(accent.color.opacity(0.11), in: Capsule())
                // 鼓大时保持中心不动，两边一起往外涨
                .offset(x: base.midX - w / 2, y: base.midY - h / 2)
                // 关键：动画只认 snapToken。拖拽中 token 恒定，位置逐帧变化直接落地
                // ——加任何动画都会让滑块滞后于手指，就不跟手了。按下和松手时 token
                // 变一次，鼓起/缩回和吸附到目标标签由同一条 spring 一起完成。
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.78), value: tabSliderSnapToken)
        }
    }

    /// 拖拽时滑块自身的膨胀倍率——只是这块玻璃变大，不放大底下的文字
    /// （那是 UITabBar 的私有能力，见 `tabBar` 里的说明）。纵向这档恰好吃满容器的
    /// 3pt 内边距，再大就会溢出横向 ScrollView 的内容高度、被裁掉上下两头。
    private static let tabSliderGrowX: CGFloat = 1.06
    private static let tabSliderGrowY: CGFloat = 1.20

    /// 滑块动画的触发依据。拖拽中恒为 `(true, nil)`，手指怎么移都不触发动画；
    /// 按下、松手、键盘切换会让它变一次，那一下才走 spring。
    private struct TabSliderSnapToken: Equatable {
        let dragging: Bool
        let filter: QuickFilter?
    }

    private var tabSliderSnapToken: TabSliderSnapToken {
        tabDragX != nil
            ? TabSliderSnapToken(dragging: true, filter: nil)
            : TabSliderSnapToken(dragging: false, filter: selectedFilter)
    }

    /// 这排标签按显示顺序排好的 frame。`tabFrames` 是字典、无序，
    /// 插值和命中测试都得按屏幕上的左右顺序来。
    private var orderedTabs: [(filter: QuickFilter, frame: CGRect)] {
        filterItems.compactMap { item in tabFrames[item.filter].map { (item.filter, $0) } }
    }

    /// 滑块的目标位置与尺寸（不含拖拽膨胀）。拖拽中在相邻两个标签之间按手指位置
    /// 连续插值：中心严格跟着手指，宽度在两个标签的宽度之间线性过渡——标签宽度
    /// 不一（「全部」vs「AI Agent」差一倍），只挪位置不插宽度的话滑块扫到窄标签上
    /// 会明显盖出去一截。
    private var tabSliderBaseFrame: CGRect? {
        let ordered = orderedTabs
        guard let first = ordered.first, let last = ordered.last else { return nil }
        guard let x = tabDragX else { return tabFrames[selectedFilter] }
        guard ordered.count > 1 else { return first.frame }
        // 钳在首末标签的中心之间：再往外滑块就该整块探出这一排了
        let clamped = min(max(x, first.frame.midX), last.frame.midX)
        let i = (0..<(ordered.count - 1)).first {
            clamped >= ordered[$0].frame.midX && clamped <= ordered[$0 + 1].frame.midX
        } ?? 0
        let lo = ordered[i].frame, hi = ordered[i + 1].frame
        let span = hi.midX - lo.midX
        let t = span > 0 ? (clamped - lo.midX) / span : 0
        let w = lo.width + (hi.width - lo.width) * t
        return CGRect(x: clamped - w / 2, y: lo.minY, width: w, height: lo.height)
    }

    /// 整排共用的拖拽手势：`minimumDistance: 0` 让它同时承担「点一下」和
    /// 「按住横扫」。扫的过程只更新滑块位置，松手才把筛选落到 store。
    @available(macOS 26.0, *)
    private var tabDragGesture: some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(TAB_STRIP_COORD_SPACE))
            .onChanged { value in
                // 纵向拉开够远 = 反悔，滑块弹回真实筛选，继续拖也不再跟随
                guard isWithinTabStrip(value.location) else {
                    tabDragX = nil
                    return
                }
                if tabDragOrigin == nil { tabDragOrigin = tabHit(atX: value.location.x) }
                tabDragX = value.location.x
            }
            .onEnded { value in
                let origin = tabDragOrigin
                tabDragOrigin = nil
                guard isWithinTabStrip(value.location),
                      let hit = tabHit(atX: value.location.x) else {
                    // 反悔：滑块滑回真实筛选，不改数据
                    tabDragX = nil
                    return
                }
                commitTab(hit, wasOrigin: origin == hit)
            }
    }

    /// 落地一次筛选切换。`wasOrigin` 表示手指按下和抬起都在同一个标签上——
    /// 只有这种「原地点击」才保留「再点一下选中项 = 取消筛选」的老语义；
    /// 从别处拖过来落在选中项上是普通选中，不能反手把人清回全部。
    private func commitTab(_ filter: QuickFilter, wasOrigin: Bool) {
        let target: QuickFilter = (wasOrigin && selectedFilter == filter) ? .all : filter
        withAnimation(.snappy(duration: 0.28)) {
            selectedFilter = target
            // 必须和 selectedFilter 同一个事务里清掉：分两次写会让滑块先弹回旧位置
            // 再滑到新位置，横扫到底松手时非常明显。
            tabDragX = nil
            isSearchFocused = true
        }
    }

    /// 手指是否还在这排标签的纵向范围内（横向越界不算，见 `tabHit`）。
    private func isWithinTabStrip(_ point: CGPoint) -> Bool {
        guard let anyFrame = orderedTabs.first?.frame else { return false }
        return point.y > anyFrame.minY - TAB_DRAG_CANCEL_SLOP
            && point.y < anyFrame.maxY + TAB_DRAG_CANCEL_SLOP
    }

    /// 按 x 找标签。横向拖出两端不取消、而是钳到首/末个——一路扫到头是选第一个/
    /// 最后一个的自然表达，在这儿判越界会让边上两个标签特别难选中。
    private func tabHit(atX x: CGFloat) -> QuickFilter? {
        let ordered = orderedTabs
        guard let first = ordered.first, let last = ordered.last else { return nil }
        if x <= first.frame.minX { return first.filter }
        if x >= last.frame.maxX { return last.filter }
        return ordered.first { x >= $0.frame.minX && x < $0.frame.maxX }?.filter ?? last.filter
    }

    private var availableGroupsForTab: [(name: String, icon: String, count: Int, preservesItems: Bool)] {
        store.sidebarCounts.byGroup.filter { $0.count > 0 }
    }

    /// 选中滑块相对容器的提亮/压暗量。深色外观往白走、浅色外观往黑走——两边都是
    /// 「离容器更远一档」，所以同一个 .regular 容器上滑块都能显出来。
    private var sliderTint: Color {
        accent.color.opacity(colorScheme == .dark ? 0.39 : 0.23)
    }

    /// 点击、按键、滑动和筛选共用同一份可见顺序。
    private var filterItems: [(filter: QuickFilter, label: String)] {
        var items: [(filter: QuickFilter, label: String)] = []
        // 全部 / 各内容类型：顺序和显隐都来自设置
        let sortable = QuickPanelSettings.resolvedTabItems(from: tabOrderRaw)
        let hidden = QuickPanelSettings.hiddenTabIDs(from: hiddenTabTypesRaw)
        for tab in QuickPanelSettings.displayTabs(sortable, hidden: hidden) {
            switch tab {
            case .pinned: items.append((.pinned, tab.label))
            case .all: items.append((.all, tab.label))
            case .sms:
                // 没开短信转发的用户一条都没有，标签不该占位
                if store.sidebarCounts.sms > 0 { items.append((.sms, tab.label)) }
            case .type(let type):
                if secondaryRow == .types, availableContentTypes.contains(type) {
                    items.append((.type(type), type.label))
                }
            }
        }
        // 分组和 AI 不参与自定义排序：分组随用户建删动态增减，没法预先排。
        if secondaryRow == .groups {
            items += availableGroupsForTab.map { (QuickFilter.group($0.name), $0.name) }
        }
        if store.sidebarCounts.aiAgent > 0 {
            items.append((.aiAgent, L10n.tr("filter.aiAgent")))
        }
        return items
    }

    private func isTabVisible(_ tab: QuickPanelTabItem) -> Bool {
        !QuickPanelSettings.hiddenTabIDs(from: hiddenTabTypesRaw).contains(tab.storageID)
    }

    /// 标签栏一项都不剩时整排卸掉，别留一条空白占着高度。
    private var shouldShowTabBar: Bool { !filterItems.isEmpty }

    /// 面板打开时的兜底筛选：默认就是「全部」，只有它被用户关掉了才退到第一个可见标签。
    ///
    /// 不能直接取 `filterItems.first`——默认顺序第一个是「置顶」，那样每次打开面板都
    /// 落在置顶上，等于悄悄换掉了默认视图。
    private var fallbackTabFilter: QuickFilter {
        isTabVisible(.all) ? .all : (filterItems.first?.filter ?? .all)
    }


    // MARK: - List

    /// When the preview pane is hidden (narrow window) the list is the whole
    /// experience, so switch rows to the dense single-line scan layout.
    private var isCompactList: Bool { !layoutState.shouldShowPreview }

    private var clipList: some View {
        NativeClipHistoryList(
            rows: cachedHistoryRows,
            rowIndexByItemID: cachedHistoryRowIndexByID,
            itemsByID: cachedItemMap,
            canLoadMore: store.hasMore,
            selectedItemIDs: picks.ids,
            focusedItemID: picks.focus ?? picks.ids.first,
            scrollTargetID: focusFromHover ? nil : picks.focus,
            // 恒 false：palette 已改由 QuickPanelView 的右下角浮层承担，
            // 让列表/网格继续以为它开着会多触发一轮可见行重建。
            showCommandPalette: false,
            allowMultipleSelection: true,
            scrollAlignment: .nearest,
            itemRowHeight: QuickClipRow.rowHeight(compact: isCompactList),
            headerRowHeight: isCompactList ? QuickClipRow.headerHeight : 29,
            onItemTap: { id in
                handleItemClick(id)
            },
            onItemRightClick: { id in
                // 行上的右键靠全局事件监听（不走 SwiftUI 命中测试）：编辑框 / 拆分页里右键
                // 也会落到藏在底下的那一行，不拦就会改选中、带着列表滚动
                guard !isOnSecondaryPage, !layoutState.overlayPreview else { return }
                if !picks.ids.contains(id) {
                    picks.ids = [id]
                    picks.focus = id
                    picks.anchor = id
                }
            },
            onCommandPaletteDismiss: {
                showCommandPalette = false
                isSearchFocused = true
            },
            onLoadMore: {
                store.loadMore()
            },
            rowContent: { item, isSelected in
                QuickClipRow(
                    item: item,
                    isSelected: isSelected,
                    accessory: showsShortcutNumbers ? .shortcut(shortcutIndex(for: item)) : .time,
                    searchText: searchText,
                    compact: isCompactList,
                    showsInlineSource: layoutState.width >= QUICK_PANEL_PREVIEW_BREAKPOINT,
                    pickNumber: pickNumber(for: item)
                )
                .quickPanelHover(item.persistentModelID, pointer: singleClickPaste ? pointer : nil)
            },
            headerContent: { group in
                Text(group.label)
                    .font(.system(size: 12, weight: .medium))
                    .tracking(0.36)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                    .padding(.horizontal, isCompactList ? 25 : 22)
            },
            contextMenu: { item in
                historyItemMenuItems(item: item)
            },
            // palette 现在由 QuickPanelView 自己画浮层，列表不再挂 popover。
            // 传 EmptyView 而不是删参数：NativeClipHistoryList 还被主窗口用着，
            // 那边仍走 popover 路径，接口不动免得波及。
            commandPaletteContent: { _ in EmptyView() },
            subsequentHeaderSpacing: isCompactList ? 10 : 9,
            bottomClearance: PanelChrome.clearance + 25,
            hidesScrollerTrack: true,
            showsShortcutNumbers: showsShortcutNumbers,
            showsInlineSource: layoutState.width >= QUICK_PANEL_PREVIEW_BREAKPOINT
        )
        // 过滤条件切换时需要整棵列表重建，避免旧的 NSTableView 选择/滚动状态残留。
        .id(scrollResetToken)
    }

    // MARK: - Shelf

    private var shelfHeader: some View {
        HStack(spacing: 9) {
            shelfSearchField.frame(width: min(260, layoutState.width * 0.30))
            if shouldShowTabBar {
                tabBar.frame(maxWidth: .infinity)
            } else {
                Spacer()
            }
            panelTools
        }
        .frame(height: 42)
        .padding(.leading, 24).padding(.trailing, 21)
        .padding(.top, 16).padding(.bottom, 8)
    }

    private var shelfSearchField: some View {
        HStack(spacing: 13) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.tertiary)
            if let pill {
                pillView(for: pill)
            }
            // placeholder 自己画，理由同窗口形态的搜索栏
            TextField("", text: $searchText)
                .accessibilityLabel(L10n.tr("quick.search"))
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .focused($isSearchFocused)
                .overlay(alignment: .leading) {
                    if searchText.isEmpty, !isIMEComposing {
                        Text(L10n.tr("settings.sample.search"))
                            .font(.system(size: 16))
                            .foregroundStyle(Color(nsColor: .placeholderTextColor))
                            .lineLimit(1)
                            .allowsHitTesting(false)
                    }
                }
            if !searchText.isEmpty || pill != nil {
                Button {
                    searchText = ""
                    pill = nil
                    if let id = defaultItem?.persistentModelID { selectItem(id) }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.quaternary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, 4)
        .frame(height: 30)
    }

    private func toggleActions(fromToolbar: Bool = false, keyboard: Bool = false) {
        paletteFromToolbar = fromToolbar
        if !keyboard, !showCommandPalette, CommandPalettePanel.shared.wasJustClosedByClick { return }
        if currentItem == nil, !isMultiSelected {
            showAllShortcuts.toggle()
            return
        }
        showAllShortcuts = false
        showCommandPalette.toggle()
        if showCommandPalette { isSearchFocused = false }
    }

    private func togglePickingMode() {
        picks.toolbar(order: displayOrderItems.map(\.persistentModelID))
    }

    private var panelTools: some View {
        let narrow = layoutState.width < 620
        let size: CGFloat = narrow ? 26 : 34
        return HStack(spacing: narrow ? 0 : 3) {
            StudioIcon(symbol: "checklist", title: L10n.tr("studio.select"),
                       active: picks.isPicking, size: size, action: togglePickingMode)
            HStack(spacing: 0) {
                ForEach(QuickPanelPresentation.allCases, id: \.self) { mode in
                    let active = mode == layoutState.presentation
                    Button {
                        guard !active else { return }
                        showCommandPalette = false
                        QuickPanelWindowController.shared.switchPresentation(to: mode)
                        switchedPresentation.toggle()
                    } label: {
                        Image(systemName: mode.symbol)
                            .font(.system(size: narrow ? 12 : 15, weight: .regular))
                            .foregroundStyle(active ? accent.ink(dark: colorScheme == .dark) : Color.secondary)
                            .frame(width: size, height: 27)
                            .background {
                                if active {
                                    Capsule().fill(accent.color.opacity(0.20))
                                        .matchedGeometryEffect(id: "layout", in: layoutIndicator)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(StudioPress(scale: 0.89))
                    .help(L10n.tr(mode.titleKey))
                    .accessibilityLabel(L10n.tr(mode.titleKey))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .padding(3)
            .modifier(GlassSurface(shape: Capsule()))
            .animation(reduceMotion || !animatePanel ? nil : .timingCurve(0.23, 1.3, 0.35, 1, duration: 0.32),
                       value: layoutState.presentation)
            StudioIcon(symbol: isPanelPinned ? "pin.fill" : "pin",
                           title: L10n.tr(isPanelPinned ? "quickPanel.unpin" : "quickPanel.pin") + " (⌘T)",
                           active: isPanelPinned, size: size) {
                    isPanelPinned.toggle()
                    QuickPanelWindowController.shared.isPinned = isPanelPinned
                }
            StudioIcon(symbol: "ellipsis", title: L10n.tr("quick.actions"), active: showCommandPalette && paletteFromToolbar,
                       size: size, action: { toggleActions(fromToolbar: true) })
                .modifier(PaletteTrigger(active: showCommandPalette && paletteFromToolbar, enabled: animatePanel))
                .contextMenu {
                    Button(L10n.tr("settings.shortcuts")) { showAllShortcuts.toggle() }
                    Button(L10n.tr("menu.settings")) {
                        handleDismiss()
                        AppAction.shared.openSettings?()
                    }
                }
        }
        .fixedSize()
    }

    private var shelfStrip: some View {
        ShelfStripView(
            groups: groupedItems,
            pointer: singleClickPaste ? pointer : nil,
            focusFromHover: focusFromHover,
            focusedID: picks.focus ?? picks.ids.first,
            selectedIDs: picks.ids,
            pickOrder: picks.isPicking ? orderedSelectionIDs : [],
            showsShortcutNumbers: showsShortcutNumbers,
            shortcutIndex: { shortcutIndex(for: $0) },
            onTap: { handleItemClick($0) },
            onLoadMore: { store.loadMore() },
            contextMenu: { historyItemMenuItems(item: $0) },
            dragEnabled: !isOnSecondaryPage && !isShowingSuggestions,
            itemsForDrag: { id in
                // 拖的是勾选过的卡片：带上全部勾选，按勾选顺序；否则只带这一张
                if picks.isPicking, picks.ids.contains(id) {
                    return currentItems
                }
                return cachedItemMap[id].map { [$0] } ?? []
            },
            onDragDelivered: { items in handleShelfDragDelivered(items) },
            onFocusedCardFrame: { card, _ in
                CommandPalettePanel.shared.shelfCard = card
                ShelfPeekPanel.shared.updateAnchor(cardInWindow: card)
                if showCommandPalette { syncCommandPalettePanel() }
                if showsShelfPeek { syncShelfPeek() }
            }
        )
        // 筛选切换时整条重建，回到最左边
        .id(scrollResetToken)
    }

    /// 预览的是焦点所在的卡片（挑选中焦点和勾选可以不是同一张）
    private var shelfPeekItem: ClipItem? {
        guard let id = picks.focus ?? picks.ids.first,
              let item = cachedItemMap[id], !item.isGone else { return nil }
        return item
    }

    /// 打开预览的方向键朝屏幕中间（贴底是 ↑），收起的方向朝屏幕边缘
    private func shelfPeekKey(opening: Bool) -> String {
        (layoutState.shelfDock == .bottom) == opening ? "↑" : "↓"
    }

    /// 让预览浮窗跟上当前状态：⌘K 菜单开着、在编辑 / 拆分页面时让位
    private func syncShelfPeek() {
        guard layoutState.isShelf, showsShelfPeek, !showCommandPalette, !isOnSecondaryPage,
              let item = shelfPeekItem,
              let window = QuickPanelWindowController.shared.panelWindow, window.isVisible else {
            ShelfPeekPanel.shared.hide()
            return
        }
        ShelfPeekPanel.shared.show(content: shelfPeekContent(item), parent: window, dock: layoutState.shelfDock)
    }

    private func shelfPeekContent(_ item: ClipItem) -> some View {
        VStack(spacing: 0) {
            QuickPreviewPane(item: item, reveal: previewReveal, searchText: searchText)
                .environment(\.studioGroups, StudioGroups(store: store, assign: assignToGroup,
                                                          remove: removeFromGroup, create: showNewGroupAlert))
                .modifier(StudioTint())
                .modifier(StudioEntrance(kind: .popup, elastic: true))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
            HStack(spacing: 12) {
                Spacer()
                footerKey("↵", primaryFooterLabel(for: item))
                if canEdit(item) { footerKey("⌘E", L10n.tr("action.edit")) }
                footerKey("⌘K", L10n.tr("cmd.title"))
                footerKey(shelfPeekKey(opening: false), L10n.tr("shelf.peek.close"))
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
        }
    }

    /// 卡片拖到别的 App 并被接收：和粘贴一样算用过一次（挪到最前），然后关闭面板；固定时保持打开
    private func handleShelfDragDelivered(_ items: [ClipItem]) {
        let controller = QuickPanelWindowController.shared
        guard !controller.isPinned else { return }
        let alive = items.filter { !$0.isGone }
        let now = Date()
        for item in alive { item.lastUsedAt = now }
        if let context = alive.first?.modelContext {
            ClipItemStore.saveAndNotifyLastUsed(context)
        }
        // 用户已经在目标 App 里松手了，不把焦点抢回原来的 App；条滑回边缘
        controller.dismiss(animated: true)
    }

    /// 贴边条按 ←→：挑选中只移动焦点，已勾选的不动；否则和列表一样单选移动
    private func shelfMove(_ delta: Int) {
        guard picks.isPicking else {
            moveSelection(delta)
            return
        }
        var items = displayOrderItems
        let cursorID = picks.focus ?? picks.ids.first ?? items.first?.persistentModelID
        guard let index = items.firstIndex(where: { $0.persistentModelID == cursorID }) else { return }
        let next = index + delta
        guard next >= 0 else { return }
        if next >= items.count {
            store.loadMore()
            items = displayOrderItems
            guard next < items.count else { return }
        }
        picks.focus = items[next].persistentModelID
    }

    /// 粘贴目标：「粘贴到 X」，没开自动粘贴时是「复制到剪贴板」。窗口形态和贴边条的底栏共用
    private var pasteTargetLabel: some View {
        let name = targetApp?.localizedName
        let caption = quickPanelAutoPaste ? (name.map { L10n.tr("quick.pasteTo", $0) } ?? "PasteMemo")
            : L10n.tr("quick.copyToClipboard")
        return HStack(spacing: 6) {
            if quickPanelAutoPaste, let icon = targetApp?.icon {
                Image(nsImage: icon).resizable().frame(width: 26, height: 26)
            } else {
                Image(systemName: "clipboard")
            }
            if layoutState.width >= 620 { Text(caption).font(.system(size: 13)) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(caption)
        .help(caption)
    }

    // MARK: - Image Grid

    private var imageGridView: some View {
        QuickImageGridView(
            items: displayOrderItems,
            pointer: singleClickPaste ? pointer : nil,
            focusFromHover: focusFromHover,
            columnCount: imageGridColumnCount,
            columnWidth: imageGridColumnWidth,
            // 标签级焦点时隐藏选中/焦点描边（此时方向键切分类，不该看起来像在选图）；
            // 选中状态本身保留——回车仍能直接粘贴当前选中项。
            selectedItemIDs: isGridFocused ? picks.ids : [],
            focusedItemID: isGridFocused ? (picks.focus ?? picks.ids.first) : nil,
            // 恒 false：palette 已改由 QuickPanelView 的右下角浮层承担，
            // 让列表/网格继续以为它开着会多触发一轮可见行重建。
            showCommandPalette: false,
            onTap: { id in handleItemClick(id) },
            onCommandPaletteDismiss: {
                showCommandPalette = false
                isSearchFocused = true
            },
            onLoadMore: { store.loadMore() },
            contextMenu: { item in historyItemMenuItems(item: item) },
            commandPalette: { item in
                CommandPaletteContent(
                    item: item, reveal: previewReveal,
                    isMultiSelected: isMultiSelected,
                    manualRules: manualRulesForPalette(items: [item]),
                    preservedGroupNames: SmartGroupRetention.preservedGroupNames(in: modelContext),
                    onAction: { handleCommandAction($0) },
                    onDismiss: { showCommandPalette = false; isSearchFocused = true }
                )
            }
        )
        .id(scrollResetToken)
        // 离开瀑布流（切走/关面板）后，把网格解码留下的高水位脏页还给系统。
        .onDisappear { ImageCache.shared.reclaimFreedMemory() }
    }

    // MARK: - Empty State

    private var isFilterActive: Bool {
        selectedFilter != .all || !searchText.isEmpty || pill != nil
    }

    private var emptyStateView: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "magnifyingglass")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.quaternary)
            Text(L10n.tr("empty.noResults"))
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Preview

    private var historyWithPreview: some View {
        HStack(spacing: 0) {
            clipList.frame(width: layoutState.historyWidth)
            if layoutState.shouldShowPreview {
                previewPane
                    .padding(.leading, 13).padding(.trailing, 19)
                    .padding(.bottom, PanelChrome.clearance)
                    .transition(.opacity.combined(with: .offset(x: 13)))
            }
        }
    }

    private func zoomCard(_ item: ClipItem) -> some View {
        ZStack {
            Color.black.opacity(0.4)
                .contentShape(Rectangle())
                .onTapGesture { closeZoom() }
            QuickPreviewPane(item: item, reveal: previewReveal, searchText: searchText, enlarged: true)
                .padding(12)
                .frame(maxWidth: item.contentType == .image ? 930 : 624)
                .foregroundStyle(colorScheme == .dark ? Color.pm(0xf5f4f5) : Color.pm(0x24232a))
                .background(colorScheme == .dark ? Color.pm(0x2e2d32) : Color.pm(0xf2f1f2),
                            in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(.white.opacity(0.24)).allowsHitTesting(false))
                .shadow(color: .black.opacity(0.46), radius: 35, y: 15)
                .overlay(alignment: .bottomTrailing) {
                    Button(action: closeZoom) {
                        Image(systemName: "xmark")
                            .font(.system(size: 14))
                            .frame(width: 34, height: 34)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(L10n.tr("quick.close"))
                    .buttonStyle(StudioPress()).padding(12)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
                .modifier(PanelZoomEntrance(enabled: animatePanel && !reduceMotion))
        }
    }

    private func closeZoom() {
        layoutState.temporaryPreview = false
        isSearchFocused = true
    }

    @ViewBuilder
    private var previewPane: some View {
        if isMultiSelected {
            multiSelectPreview
        } else if let item = currentItem {
            QuickPreviewPane(item: item, reveal: previewReveal, searchText: searchText, expand: previewSelection)
                .environment(\.studioGroups, StudioGroups(store: store, assign: assignToGroup,
                                                          remove: removeFromGroup, create: showNewGroupAlert))
        } else {
            VStack(spacing: 8) {
                Image(systemName: "square.text.square")
                    .font(.system(size: 24))
                    .foregroundStyle(.quaternary)
                Text(L10n.tr("empty.message"))
                    .font(.system(size: 12))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var multiSelectPreview: some View {
        VStack(spacing: 12) {
            Image(systemName: "square.stack.3d.up")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
            Text(L10n.tr("quick.multiSelected", picks.ids.count))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
            Text(L10n.tr("quick.batchPaste"))
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Command Palette Overlay
    /// 只有贴边条需要卡片坐标。普通列表与图片网格都从操作按钮所在的一侧展开。
    private func syncCommandPalettePanel() {
        if showCommandPalette, currentItem == nil, !isMultiSelected {
            showCommandPalette = false
        }
        guard showCommandPalette,
              let window = QuickPanelWindowController.shared.panelWindow,
              !layoutState.isShelf || CommandPalettePanel.shared.shelfCard != .zero else {
            CommandPalettePanel.shared.hide()
            return
        }
        CommandPalettePanel.shared.show(
            content: paletteCard(),
            width: PALETTE_WIDTH,
            parent: window,
            fromToolbar: paletteFromToolbar,
            shelfDock: layoutState.isShelf ? layoutState.shelfDock : nil,
            onDismiss: {
                showCommandPalette = false
                isSearchFocused = true
            }
        )
    }

    /// 菜单卡片本体。这里不能加 .shadow：套在玻璃上会让整块卡片退化成实色。投影由
    /// CommandPalettePanel 在另一个透明子窗口里画（见其类注释）。
    @ViewBuilder
    private func paletteCard() -> some View {
        // ScrollView 已挪进 CommandPaletteContent（要和 selectedIndex 同处一个 view
        // 才能让键盘焦点带着滚动条走），这里只负责限宽限高。
        let selection = isMultiSelected ? currentItems : []
        let card = CommandPaletteContent(
            item: currentItem, reveal: previewReveal,
            isMultiSelected: isMultiSelected,
            selection: selection,
            manualRules: manualRulesForPalette(items: isMultiSelected ? selection : currentItem.map { [$0] } ?? []),
            preservedGroupNames: SmartGroupRetention.preservedGroupNames(in: modelContext),
            canEdit: !isPanelPinned,
            canSplit: !isPanelPinned,
            onAction: { handleCommandAction($0) },
            // 卡片在执行动作之后才调 onDismiss：刚从「编辑」进了编辑框，就别再把焦点抢回搜索框
            onDismiss: {
                showCommandPalette = false
                if !isOnSecondaryPage && !layoutState.temporaryPreview { isSearchFocused = true }
            },
            embedded: true, toolbar: paletteFromToolbar,
            opensDown: layoutState.isShelf ? layoutState.shelfDock == .top : paletteFromToolbar,
            showsPreviewKey: canUsePreviewSpace, enlargedLabel: layoutState.shouldShowPreview && !isImageGridActive
        )
        .frame(width: PALETTE_WIDTH)
        .frame(height: CommandPaletteContent.cardHeight)

        // 仍然是官方 glassEffect（不是实色白——那样就丢了玻璃质感），只是加一层
        // 跟随外观的 tint 把它压向「白」：菜单浮在独立窗口里，背后是桌面/别的 App，
        // 裸玻璃取到的颜色跟面板内完全不同、看着发灰。tint 用 controlBackgroundColor
        // 跟底栏胶囊同色系，浅色近白、深色深灰。
        // 不描边：立体感交给投影，一圈灰边会把边缘压平、反而像贴在背景上。
        // 直接复用底栏胶囊的 GlassSurface：同一个 modifier，背景色/边框/光晕不可能
        // 走样。此前手搓的那套（不透明对比层 + 渐变描边模拟高光）是为了压住独立
        // 窗口背后透上来的深色，但结果就是盖掉真高光再画一圈假的，越描越偏。
        card.modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: CommandPalettePanel.cornerRadius)))
            .background {
                let shape = RoundedRectangle(cornerRadius: CommandPalettePanel.cornerRadius)
                shape.fill(colorScheme == .dark ? Color.pm(0x302e34).opacity(0.78) : .white.opacity(0.72))
                    .overlay(shape.fill(RadialGradient(colors: [accent.color.opacity(0.10), .clear],
                                                        center: UnitPoint(x: 0.7, y: 1.2), startRadius: 0, endRadius: 200)))
            }
            .environment(\.studioAccent, accent)
            .tint(accent.color)
    }

    // MARK: - Edit

    /// 编辑中、且条目还在。条目编辑途中被删（主窗口删除 / 自动清理）时返回 nil，界面退回列表
    /// ——已删条目读外部存储属性会崩，视图里不能直接拿 `editingItem` 用。
    private var activeEditingItem: ClipItem? {
        guard let editingItem, !editingItem.isGone else { return nil }
        return editingItem
    }

    /// 置顶时面板拒绝成为 key（见 `QuickPanelWindowController.isPinned`），编辑框打不了字，
    /// 所以置顶状态下不放出编辑入口。多选不用在这里拦：⌘E / ⌘K 取的 `currentItem` 多选时
    /// 本来就是 nil，右键菜单则由 `beginEdit` 把被点的那行选成单选。
    private func canEdit(_ item: ClipItem) -> Bool {
        !isPanelPinned && item.isEditableText
    }

    private func beginEdit(_ item: ClipItem) {
        guard canEdit(item) else { return }
        showCommandPalette = false
        // 右键的可能不是当前选中行；选中它，保存后粘贴走的才是这一条
        selectItem(item.persistentModelID)
        editingContent = item.content
        editingItem = item
        isSearchFocused = false
    }

    private func endEdit(refocusSearch: Bool) {
        editingItem = nil
        editingContent = ""
        guard refocusSearch else { return }
        // 搜索框这一帧才重新插回视图树，下一拍再给焦点
        Task { @MainActor in isSearchFocused = true }
    }

    // MARK: - Split

    /// 编辑或拆分页开着：列表、搜索、右键都让给页面。
    private var isOnSecondaryPage: Bool {
        activeEditingItem != nil || activeSplitItem != nil
    }

    /// 拆分中、且条目还在（同 `activeEditingItem`）。
    private var activeSplitItem: ClipItem? {
        guard let splittingItem, !splittingItem.isGone else { return nil }
        return splittingItem
    }

    private func beginSplit(_ item: ClipItem) {
        guard !isPanelPinned, let source = ClipSplit.source(of: item) else { return }
        showCommandPalette = false
        selectItem(item.persistentModelID)
        splitSession = SplitSession(source: source)
        splittingItem = item
        isSearchFocused = false
        // 搜索框只是藏起来、没拆掉，焦点留在它身上的话空格会打进去
        Task { @MainActor in QuickPanelWindowController.shared.panel?.makeFirstResponder(nil) }
    }

    private func endSplit(refocusSearch: Bool) {
        splittingItem = nil
        splitSession = nil
        guard refocusSearch else { return }
        Task { @MainActor in isSearchFocused = true }
    }

    /// ⌘↵：拆成记录，回到列表、选中第一段。
    private func commitSplit() {
        guard let item = activeSplitItem, let session = splitSession, session.canConfirm else {
            NSSound.beep()
            return
        }
        let pieces = session.chosenPieces
        endSplit(refocusSearch: true)
        let result = ClipSplit.apply(pieces, replacing: item, in: modelContext)
        // 同合并：新条目要先进列表再选中，否则 onChange(of: store.items) 会把选中挪到第一行
        ClipItemStore.refreshAllStoresNow()
        if let first = result.first { selectItem(first.persistentModelID) }
    }

    /// ⌘R：拆好直接开启接力，原条留在历史里。
    private func relaySplit() {
        guard let session = splitSession, !session.isFiles, session.canConfirm else {
            NSSound.beep()
            return
        }
        let pieces = session.chosenPieces
        endSplit(refocusSearch: true)
        RelayManager.shared.addToQueue(texts: pieces)
    }

    private func handleSplitKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let session = splitSession else { return event }
        switch SplitPageKeys.handle(event, session: session) {
        case .passThrough:
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if event.keyCode == 13, flags == .command { // ⌘W
                handleDismiss()
                return nil
            }
            return event
        case .handled:
            return nil
        case .confirm:
            commitSplit()
            return nil
        case .relay:
            relaySplit()
            return nil
        case .cancel:
            endSplit(refocusSearch: true)
            return nil
        }
    }

    /// 保存改动；`thenPaste` 时接着走和回车一样的粘贴（自动粘贴关了就是复制、目标是访达
    /// 就存进文件夹）。内容没改时 `applyEditedContent` 什么都不做，粘出去的仍是原格式。
    private func commitEdit(thenPaste: Bool) {
        guard let item = editingItem else { return }
        guard !item.isGone else {
            endEdit(refocusSearch: true)
            return
        }
        guard !editingContent.isEmpty else {
            NSSound.beep()
            return
        }
        clipboardManager.saveEdit(editingContent, to: item, context: modelContext)
        endEdit(refocusSearch: !thenPaste)
        guard thenPaste else { return }
        selectItem(item.persistentModelID)
        if currentItem === item {
            handlePaste()
        } else if quickPanelAutoPaste {
            // 列表在编辑途中刷新、把这条挤出了已加载的页：直接粘这一条
            QuickPanelWindowController.shared.dismissAndPaste(item, clipboardManager: clipboardManager)
        } else {
            copyItemToClipboardAndDismiss(item)
        }
    }

    /// 编辑时只拦这几个键，其余（方向键、回车换行、⌘C / ⌘V / ⌘Z、⌘⌫…）全部放给编辑框。
    /// 输入法组字时一个都不拦：回车选字、Esc 取消组字归输入法。
    private func handleEditingKeyDown(_ event: NSEvent) -> NSEvent? {
        if let textView = event.window?.firstResponder as? NSTextView, textView.hasMarkedText() {
            return event
        }
        let flags = event.modifierFlags
        let cmdOnly = flags.contains(.command)
            && !flags.contains(.shift) && !flags.contains(.option) && !flags.contains(.control)
        switch Int(event.keyCode) {
        case 53: // Esc
            endEdit(refocusSearch: true)
            return nil
        case 36 where cmdOnly, 76 where cmdOnly: // ⌘↩（含小键盘 Enter）；where 只管它前面那一个模式，两个都要写
            commitEdit(thenPaste: true)
            return nil
        case 1 where cmdOnly: // ⌘S
            commitEdit(thenPaste: false)
            return nil
        case 13 where cmdOnly: // ⌘W
            handleDismiss()
            return nil
        default:
            return event
        }
    }

    /// 和搜索栏同高同边距，进出编辑时下面的内容不跳。
    private var editHeader: some View {
        PageHeader(symbol: "pencil", title: L10n.tr("action.edit"))
    }

    private func editorBody(for item: ClipItem) -> some View {
        ClipTextEditor(
            hasRichText: item.richTextData != nil,
            text: editingContent,
            fontSize: QuickPanelPreviewFontSize.resolvedPoints(previewFontSizeStored),
            onTextChange: { editingContent = $0 },
            onEscape: { endEdit(refocusSearch: true) }
        )
        .padding(.horizontal, 16)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // 换条目时换一个全新的编辑框，撤销记录和光标不串
        .id(item.persistentModelID)
    }

    /// 编辑时底栏只剩这三个，且都能点：从右键菜单进来的人手在鼠标上。
    @ViewBuilder
    private func editingFooterKeys(for item: ClipItem) -> some View {
        Button { commitEdit(thenPaste: true) } label: {
            footerKey("⌘↵", primaryFooterLabel(for: item))
        }
        .buttonStyle(.plain)
        .modifier(HoverHighlight())
        .pointerCursor()
        .disabled(editingContent.isEmpty)

        Button { commitEdit(thenPaste: false) } label: {
            footerKey("⌘S", L10n.tr("action.save"))
        }
        .buttonStyle(.plain)
        .modifier(HoverHighlight())
        .pointerCursor()
        .disabled(editingContent.isEmpty)

        Button { endEdit(refocusSearch: true) } label: {
            footerKey("esc", L10n.tr("action.cancel"))
        }
        .buttonStyle(.plain)
        .modifier(HoverHighlight())
        .pointerCursor()
    }

    private var floatingControls: some View {
        Group {
            HStack(spacing: 8) {
                pasteTargetLabel
                    .padding(.horizontal, 10)
                    .frame(height: 40)
                    .modifier(GlassSurface(shape: Capsule()))
                Spacer(minLength: 0)
                if let editing = activeEditingItem {
                    editingFooterKeys(for: editing)
                } else if activeSplitItem != nil, let session = splitSession {
                    SplitFooterKeys(session: session, onConfirm: { commitSplit() },
                                    onRelay: { relaySplit() }, onCancel: { endSplit(refocusSearch: true) })
                } else {
                    studioFooterKeys
                        .padding(4)
                        .modifier(GlassSurface(shape: Capsule()))
                }
            }
            .lineLimit(1)
            .frame(height: 40)
            .overlay(alignment: .bottomTrailing) {
                if showAllShortcuts, !isOnSecondaryPage {
                    WrappingHStack(spacing: 12, lineSpacing: 6, alignment: .trailing) {
                        footerKey("←→", L10n.tr("quick.switchType"))
                        footerKey("↑↓", L10n.tr("quick.navigate"))
                        if let item = currentItem, let command = cmdEnterFooterLabel(for: item) {
                            footerKey("⌘↩", command)
                        }
                        footerKey("⌘O", cmdOFooterLabel)
                        footerKey("⌘E", L10n.tr("action.edit"))
                        footerKey("⌘T", isPanelPinned ? L10n.tr("quickPanel.unpin") : L10n.tr("quickPanel.pin"))
                        if !HotkeyManager.shared.isManagerCleared {
                            footerKey(
                                shortcutDisplayString(
                                    keyCode: HotkeyManager.shared.managerKeyCode,
                                    modifiers: HotkeyManager.shared.managerModifiers
                                ),
                                L10n.tr("menu.openMain")
                            )
                        }
                        footerKey("⌘⌫", L10n.tr("quick.delete"))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: 18)))
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(y: -48)
                    .modifier(StudioEntrance(kind: .popup, elastic: true))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }

    private var canUsePreviewSpace: Bool {
        !layoutState.isShelf && !isImageGridActive && searchText.isEmpty && !isIMEComposing
    }

    private func previewSelection() {
        if layoutState.isShelf {
            showsShelfPeek.toggle()
        } else if let item = currentItem, QuickLookHelper.shared.allowsPreview(item, reveal: previewReveal) {
            showAllShortcuts = false
            isSearchFocused = false
            layoutState.temporaryPreview = true
        }
    }

    private func actionHint(_ title: String, _ key: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Text(title).font(.system(size: 13, weight: key == "↩" ? .medium : .regular))
                if let key, layoutState.width >= 620 {
                    if key == "↩" { Text(verbatim: "↵").font(.system(size: 16)) }
                    else { PanelKeycaps(keys: key == "⌘K" ? ["⌘", "K"] : [key]) }
                }
            }
            .padding(.horizontal, layoutState.width >= 620 ? 10 : 7)
            .frame(height: 32)
            .foregroundStyle((key == "↩" || (key == "⌘K" && showCommandPalette && !paletteFromToolbar)) ? accent.ink(dark: colorScheme == .dark) : (colorScheme == .dark ? Color.pm(0xf4f3f5) : Color.pm(0x26252a)))
            .background(key == "↩" ? accent.color.opacity(0.18) : Color.clear, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(StudioPress())
        .modifier(HoverHighlight())
    }

    private var studioFooterKeys: some View {
        HStack(spacing: 2) {
            if picks.isPicking {
                Text(L10n.tr("quick.multiSelected", picks.ids.count))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if !isMultiSelected {
                if currentItem?.isSensitive == true {
                    footerKey("⌥", L10n.tr("sensitive.peek"))
                } else {
                    let hint = layoutState.isShelf ? shelfPeekKey(opening: !showsShelfPeek) :
                        (canUsePreviewSpace ? L10n.tr("relay.settings.postPasteKey.space") : nil)
                    let title = showsShelfPeek || layoutState.temporaryPreview ? "shelf.peek.close" :
                        (layoutState.shouldShowPreview && !isImageGridActive ? "quick.expandPreview" : "quick.preview")
                    actionHint(L10n.tr(title),
                               hint, action: previewSelection)
                        .disabled(currentItem == nil)
                }
            }
            actionHint(L10n.tr("quick.actions"), "⌘K") { toggleActions() }
                .background(.primary.opacity(showCommandPalette && !paletteFromToolbar ? 0.09 : 0), in: Capsule())
                .modifier(PaletteTrigger(active: showCommandPalette && !paletteFromToolbar, enabled: animatePanel))
            if isMultiSelected {
                let title = quickPanelAutoPaste ? L10n.tr(isTargetFinder ? "quick.saveToFolder" : "quick.batchPaste") : L10n.tr("action.copy")
                actionHint(title, "↩") { handleMultiPaste(asPlainText: false) }
            } else if let item = currentItem {
                actionHint(primaryFooterLabel(for: item), "↩") { handlePaste() }
            }
        }
        .layoutPriority(1)
    }

    private func primaryFooterLabel(for item: ClipItem) -> String {
        if quickPanelAutoPaste {
            if item.pasteableImageData != nil, canPasteToFinderFolder {
                return L10n.tr("quick.pasteImage")
            }
            if canSaveTextToFolder {
                return L10n.tr("quick.saveToFolder")
            }
            return L10n.tr("quick.pasteAction")
        }

        if isFileBasedItem(item) {
            return L10n.tr("quick.copyPath")
        }

        return L10n.tr("action.copy")
    }

    private func cmdEnterFooterLabel(for item: ClipItem) -> String? {
        if isFileBasedItem(item) {
            return quickPanelAutoPaste ? L10n.tr("quick.pastePath") : L10n.tr("quick.copyPath")
        }

        if canSaveTextToFolder {
            return L10n.tr("quick.saveToFolder")
        }

        if [.text, .code, .color, .email, .phone, .link].contains(item.contentType) {
            return quickPanelAutoPaste ? L10n.tr("action.pasteAsPlainText") : L10n.tr("cmd.copyAsPlainText")
        }

        return nil
    }

    private func cmdEnterPaletteLabel(for item: ClipItem) -> String {
        // 这里只服务 ⌘K 面板里的“次级动作”标签与执行，保持和面板文案一致，
        // 不复用 footer 文案，避免被 quickPanelAutoPaste 的复制/粘贴分支影响。
        switch item.contentType {
        case .text, .code, .color, .email, .phone, .mixed, .link:
            return L10n.tr("cmd.pasteAsPlainText")
        case .image, .file, .document, .archive, .application, .video, .audio:
            return L10n.tr("cmd.pastePath")
        }
    }

    private func footerKey(_ key: String, _ label: String) -> some View {
        FooterKeyLabel(key: key, label: label)
    }

    /// Right-click menu for a history row (AppKit `NSMenu`, see `NativeMenu.swift`).
    private func historyItemMenuItems(item: ClipItem) -> [NativeMenuItem] {
        guard !isOnSecondaryPage else { return [] }
        let itemID = item.persistentModelID
        var menu: [NativeMenuItem] = []

        if isMultiSelected, picks.ids.contains(itemID) {
            let items = currentItems
            // 复制置顶，与主窗口右键菜单一致
            menu.append(.item(L10n.tr("action.mergeCopy")) { copyItemsToClipboard(items) })
            let hasPinned = items.contains(where: \.isPinned)
            menu.append(.item(hasPinned ? L10n.tr("action.unpin") : L10n.tr("action.pin")) {
                ActionExecutor.applyMetadata([hasPinned ? .unpin : .pin], to: items, context: modelContext)
            })
            let hasSensitive = items.contains(where: \.isSensitive)
            menu.append(.item(hasSensitive ? L10n.tr("sensitive.unmarkSensitive") : L10n.tr("sensitive.markSensitive")) {
                ActionExecutor.applyMetadata([hasSensitive ? .unmarkSensitive : .markSensitive], to: items, context: modelContext)
            })
            menu.append(.separator)
            menu.append(groupMenuItem(items: items))
            if items.contains(where: { $0.groupName != nil }) {
                menu.append(.item(L10n.tr("action.removeFromGroup")) { removeFromGroup(items: items) })
            }
            menu.append(.separator)
            menu.append(.item(L10n.tr("relay.addToQueue")) { RelayManager.shared.addToQueue(clipItems: items) })
            menu.append(.separator)
            menu.append(.item(L10n.tr("action.delete"), destructive: true) { handleDeleteSelected() })
            return menu
        }

        // 复制置顶，与主窗口右键菜单一致
        menu.append(.item(L10n.tr("action.mergeCopy")) {
            copyItemsToClipboard([item])
            selectItem(itemID)
        })
        if canEdit(item) {
            menu.append(.item(L10n.tr("action.edit")) { beginEdit(item) })
        }
        if !isPanelPinned, ClipSplit.canSplit(item) {
            menu.append(.item(L10n.tr("action.split")) { beginSplit(item) })
        }
        menu.append(.item(item.isPinned ? L10n.tr("action.unpin") : L10n.tr("action.pin")) {
            ActionExecutor.applyMetadata([item.isPinned ? .unpin : .pin], to: [item], context: modelContext)
            selectItem(itemID)
        })
        menu.append(.item(item.isSensitive ? L10n.tr("sensitive.unmarkSensitive") : L10n.tr("sensitive.markSensitive")) {
            ActionExecutor.applyMetadata([item.isSensitive ? .unmarkSensitive : .markSensitive], to: [item], context: modelContext)
            selectItem(itemID)
        })
        if ProManager.AUTOMATION_ENABLED {
            let manualRules = fetchEnabledRules()
                .filter { $0.triggerMode == .manual && $0.matches(item: item, targetAppBundleID: pasteTargetBundleID) }
            if !manualRules.isEmpty {
                menu.append(.separator)
                menu.append(.submenu(L10n.tr("cmd.automation"), manualRules.map { rule in
                    .item(rule.isBuiltIn ? L10n.tr(rule.name) : rule.name) {
                        ActionExecutor.apply(rule, to: [item], host: QuickPanelWindowController.shared, context: modelContext)
                    }
                }))
            }
        }
        menu.append(.separator)
        menu.append(groupMenuItem(items: [item]))
        if item.groupName != nil {
            menu.append(.item(L10n.tr("action.removeFromGroup")) {
                removeFromGroup(items: [item])
                selectItem(itemID)
            })
        }
        menu.append(.separator)
        if !item.content.isEmpty || item.imageData != nil {
            menu.append(.item(L10n.tr("relay.addToQueue")) { RelayManager.shared.addToQueue(clipItems: [item]) })
        }
        menu.append(.separator)
        menu.append(.item(L10n.tr("action.copyDebugInfo")) { copyDebugInfo(for: item) })
        menu.append(.separator)
        menu.append(.item(L10n.tr("action.delete"), destructive: true) { deleteItem(item) })
        return menu
    }

    // MARK: - Actions

    private func moveSelection(_ delta: Int, extendSelection: Bool = false) {
        var items = displayOrderItems
        guard !items.isEmpty else { return }
        let cursorID = picks.focus ?? picks.ids.first ?? items.first?.persistentModelID
        guard let currentIdx = items.firstIndex(where: { $0.persistentModelID == cursorID }) else { return }
        let next = currentIdx + delta
        if next < 0 { return }
        if next >= items.count {
            store.loadMore()
            items = displayOrderItems
            if next >= items.count { return }
        }
        let targetID = items[next].persistentModelID
        if extendSelection {
            picks.extend(to: targetID, from: picks.anchor ?? cursorID ?? targetID,
                         rows: items.map(\.persistentModelID))
        } else {
            selectItem(targetID)
            picks.anchor = nil
        }
    }

    /// 瀑布流网格的四向键盘移动。用与渲染相同的 `imageGridColumnCount` 建布局，
    /// 取目标方向上视觉最近的格子，更新焦点 + 单选（粘贴/复制照旧读 picks.ids）。
    /// - Returns: 是否真的移动了（边缘无相邻格时返回 false；↑ 用它判断"到顶了，该退回标签级"）。
    @discardableResult
    private func moveGrid(_ direction: MasonryLayout.Direction) -> Bool {
        let items = displayOrderItems
        guard !items.isEmpty else { return false }
        let cursorID = picks.focus ?? picks.ids.first ?? items.first?.persistentModelID
        guard let cursorID else { return false }
        // 必须与渲染用同一对 (列数, 列宽)：列分配受常量间距影响，列宽不同会算出不同布局。
        let layout = MasonryLayout(
            items: items,
            columnCount: imageGridColumnCount,
            columnWidth: imageGridColumnWidth,
            spacing: Self.imageGridSpacing
        )
        guard let targetID = layout.neighbor(of: cursorID, direction) else { return false }
        if picks.isPicking {
            picks.focus = targetID
        } else {
            selectItem(targetID)
            picks.anchor = nil
        }
        return true
    }

    private func installKeyMonitor() {
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            guard HotkeyManager.shared.isQuickPanelVisible else { return event }
            OptionKeyMonitor.shared.isOptionPressed = event.modifierFlags.contains(.option)
            commandHoldTask?.cancel()
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
                commandHoldTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    showsShortcutNumbers = true
                }
            } else {
                showsShortcutNumbers = false
            }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard HotkeyManager.shared.isQuickPanelVisible else { return event }
            // 面板上开着模态窗（新建分组等）：键全归它。这个监听是整个 App 的，不放行的话
            // 回车会粘贴面板里选中的条目、Esc 会关面板，而不是确认 / 取消对话框。
            guard NSApp.modalWindow == nil else { return event }
            pointer.reset()
            focusFromHover = false
            userInteractedSinceShow = true
            commandHoldTask?.cancel()
            let hasShift = event.modifierFlags.contains(.shift)
            let hasCmd = event.modifierFlags.contains(.command)
            let hasControl = event.modifierFlags.contains(.control)

            if layoutState.overlayPreview {
                if event.keyCode == 53 || (event.keyCode == 49 && !hasCmd && !hasControl) {
                    if !event.isARepeat { closeZoom() }
                    return nil
                }
                if hasCmd && event.keyCode == 40 {
                    closeZoom()
                    toggleActions(keyboard: true)
                    return nil
                }
                if !hasCmd && (event.keyCode == 36 || event.keyCode == 76) { return nil }
                return event
            }
            if let editing = editingItem {
                // 条目在编辑途中被删了（主窗口 / 自动清理）：退出编辑，这个键照常处理
                if editing.isGone {
                    endEdit(refocusSearch: true)
                } else {
                    return handleEditingKeyDown(event)
                }
            }
            if let splitting = splittingItem {
                // 同上：拆分途中条目没了就退回列表
                if splitting.isGone {
                    endSplit(refocusSearch: true)
                } else {
                    return handleSplitKeyDown(event)
                }
            }

            if showCommandPalette {
                if event.window === CommandPalettePanel.shared.panelWindow { return event }
                // NSPopover 内的键盘监听偶发收不到字母键，这里只对高频字母快捷键做一层兜底，
                // 用最小改动修复「⌘K 后按 P 无反应」。
                switch Int(event.keyCode) {
                case 53:
                    showCommandPalette = false
                    isSearchFocused = true
                    return nil
                case 40 where hasCmd:
                    showCommandPalette = false
                    isSearchFocused = true
                    return nil
                case 13 where hasCmd:
                    showCommandPalette = false
                    isSearchFocused = true
                    return nil
                case 35 where !hasControl:
                    // 和面板里那行保持一致：有链接可开时 `P` 是「打开链接」，
                    // 判定同样来自 TextEntityExtractor.openableLink
                    if let item = currentItem,
                       let link = TextEntityExtractor.openableLink(for: item) {
                        handleCommandAction(.openLink(
                            url: link.url, display: link.display, primary: true
                        ))
                        return nil
                    }
                    if let item = currentItem, item.contentType != .color {
                        handleCommandAction(.cmdEnter(
                            label: cmdEnterPaletteLabel(for: item), hasKey: true
                        ))
                        return nil
                    }
                    if isMultiSelected {
                        handleCommandAction(.cmdEnter(label: L10n.tr("cmd.pasteAsPlainText"), hasKey: true))
                        return nil
                    }
                    return event
                case 9:
                    handleCommandAction(.paste)
                    return nil
                default:
                    return event
                }
            }

            // Group suggestion keyboard navigation
            if isShowingSuggestions {
                let total = totalSuggestionCount
                switch Int(event.keyCode) {
                case 125: // Down
                    groupSuggestionIndex = (groupSuggestionIndex + 1) % total
                    return nil
                case 126: // Up
                    groupSuggestionIndex = groupSuggestionIndex <= 0 ? total - 1 : groupSuggestionIndex - 1
                    return nil
                case 36: // Enter
                    if groupSuggestionIndex >= 0, groupSuggestionIndex < total {
                        let groups = currentSuggestionGroups
                        let types = currentSuggestionTypes
                        let apps = currentSuggestionApps
                        if groupSuggestionIndex < groups.count {
                            let g = groups[groupSuggestionIndex]
                            selectSuggestion(.group(name: g.name, icon: g.icon, count: g.count))
                        } else if groupSuggestionIndex < groups.count + types.count {
                            let t = types[groupSuggestionIndex - groups.count]
                            selectSuggestion(.type(t))
                        } else {
                            let a = apps[groupSuggestionIndex - groups.count - types.count]
                            selectSuggestion(.app(name: a.name, count: a.count))
                        }
                        return nil
                    }
                default: break
                }
            }

            // Open main window with the user-configured manager shortcut.
            // Placed after group suggestion navigation so bare-key shortcuts
            // (rare but possible) don't steal Enter/arrows from the suggestion UI.
            if eventMatchesShortcut(
                event: event,
                keyCode: HotkeyManager.shared.managerKeyCode,
                modifiers: HotkeyManager.shared.managerModifiers
            ) {
                handleDismiss()
                AppAction.shared.openMainWindow?()
                return nil
            }

            // 贴边条：←→ 在卡片间移动（分类改用 ⇥ 切）；空格勾选；挑选中 esc 先取消勾选。
            // ↑↓ 留给朝屏幕中间展开的预览（第 3 批），这里先吃掉，不落到列表的上下移动。
            if layoutState.isShelf {
                switch Int(event.keyCode) {
                case 123, 124:
                    let delta = event.keyCode == 123 ? -1 : 1
                    if hasShift {
                        moveSelection(delta, extendSelection: true)
                    } else {
                        shelfMove(delta)
                    }
                    return nil
                case 125, 126:
                    // 朝屏幕中间展开预览：贴底按 ↑、贴顶按 ↓；反方向收起
                    let towardCenter = (event.keyCode == 126) == (layoutState.shelfDock == .bottom)
                    showsShelfPeek = towardCenter && shelfPeekItem != nil
                    return nil
                case 53 where showsShelfPeek:
                    showsShelfPeek = false
                    return nil
                case 49 where searchText.isEmpty && !hasCmd && !hasControl:
                    // 输入法组字时空格是选字，交给输入框
                    if let textView = event.window?.firstResponder as? NSTextView, textView.hasMarkedText() {
                        return event
                    }
                    picks.space(order: displayOrderItems.map(\.persistentModelID))
                    return nil
                case 53 where picks.isPicking:
                    let focus = picks.focus ?? picks.ids.first
                    picks.endPicking()
                    picks.ids = focus.map { [$0] } ?? []
                    return nil
                default:
                    break
                }
            }

            // 图片瀑布流模式的两级焦点：
            // 标签级（默认）——←→ 继续切分类、↓ 进入网格；
            // 图片级——←→↑↓ 四向移动、space 切多选、顶行 ↑ 退回标签级。
            // 切换类型（Tab=48）、粘贴（Enter=36）、Cmd+C/删除/数字 等仍落到下面共享 switch。
            if isImageGridActive {
                if isGridFocused {
                    switch Int(event.keyCode) {
                    case 126: // ↑ 顶行时退出网格，焦点回到「图片」标签
                        if !moveGrid(.up) { isGridFocused = false }
                        return nil
                    case 125: moveGrid(.down); return nil
                    case 123: moveGrid(.left); return nil
                    case 124: moveGrid(.right); return nil
                    case 49: picks.space(order: displayOrderItems.map(\.persistentModelID)); return nil // Space
                    default: break
                    }
                } else {
                    switch Int(event.keyCode) {
                    case 125: // ↓ 进入网格：第一张图获取焦点
                        if let first = displayOrderItems.first?.persistentModelID {
                            isGridFocused = true
                            selectItem(first)
                        }
                        return nil
                    case 126: return nil // 标签级 ↑ 无操作（不落到列表 moveSelection）
                    default: break // ←→ 落到共享 switch 继续切分类
                    }
                }
            }

            switch Int(event.keyCode) {
            case 49 where canUsePreviewSpace && event.modifierFlags.intersection([.command, .control, .shift]).isEmpty:
                if event.modifierFlags.contains(.option), currentItem?.isSensitive != true { return event }
                guard let item = currentItem, QuickLookHelper.shared.allowsPreview(item, reveal: previewReveal),
                      (event.window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return event }
                if !event.isARepeat { previewSelection() }
                return nil
            case 53 where showAllShortcuts:
                showAllShortcuts = false
                return nil
            case 53 where picks.isPicking:
                togglePickingMode()
                return nil
            case 126: moveSelection(-1, extendSelection: hasShift); return nil
            case 125: moveSelection(1, extendSelection: hasShift); return nil
            case 123: switchType(-1); return nil
            case 124: switchType(1); return nil
            case 45:
                if hasControl {
                    moveSelection(1, extendSelection: hasShift)
                    return nil
                }
                return event
            case 35:
                if hasControl && !hasCmd {
                    moveSelection(-1, extendSelection: hasShift)
                    return nil
                }
                return event
            case 40: // Cmd+K
                if hasCmd {
                    toggleActions(keyboard: true)
                    if showCommandPalette {
                        isSearchFocused = false
                        // 网格模式下命令面板锚在焦点格上，标签级时先落焦到当前选中图
                        if isImageGridActive { isGridFocused = true }
                    }
                    return nil
                }
                return event
            case 14: // Cmd+E — 编辑当前条目
                if hasCmd, !hasShift, !hasControl {
                    if let item = currentItem, canEdit(item) { beginEdit(item) }
                    return nil
                }
                return event
            case 17: // Cmd+T — 切换置顶（置顶后面板让出焦点，取消置顶请用 Esc 或图钉按钮）
                if hasCmd {
                    isPanelPinned.toggle()
                    QuickPanelWindowController.shared.isPinned = isPanelPinned
                    return nil
                }
                return event
            case 48: switchType(hasShift ? -1 : 1); return nil  // Tab / Shift+Tab
            case 13: // Cmd+W
                if hasCmd { handleDismiss(); return nil }
                return event
            case 53:
                if isShowingSuggestions {
                    // Dismiss the `/` submenu without clearing the box, and run the
                    // query as a literal content search. Covers "I wanted to search
                    // content but the app/group menu popped up" — Esc escapes the menu,
                    // keeps "/cla", and searches it as text. Re-typing `/` from an empty
                    // box brings the submenu back.
                    userTypedSlash = false
                    store.searchText = searchText
                    groupSuggestionIndex = -1
                    return nil
                }
                if let qlPanel = QLPreviewPanel.shared(), qlPanel.isVisible {
                    qlPanel.orderOut(nil)
                    return nil
                }
                // Esc 优先清 pill（`/` 选择），pill 不在时关闭面板
                if pill != nil {
                    pill = nil
                    searchText = ""
                    isSearchFocused = true
                    return nil
                }
                handleDismiss(); return nil
            case 43: // Cmd+,
                if hasCmd {
                    handleDismiss()
                    AppAction.shared.openSettings?()
                    return nil
                }
                return event
            case 8: // Cmd+C
                if hasCmd {
                    // Check if preview area has text selected
                    if let textView = event.window?.firstResponder as? NSTextView,
                       textView.selectedRange().length > 0 {
                        return event // let system copy selected text
                    }
                    let items = isMultiSelected ? currentItems : (currentItem.map { [$0] } ?? [])
                    if !items.isEmpty { copyItemsFullFidelity(items, dismissAfterCopy: true, playSound: true) }
                    return nil
                }
                return event
            case 51:
                if hasCmd {
                    if isSearchFocused, !searchText.isEmpty { return event }
                    handleDeleteSelected(); return nil
                }
                if isSearchFocused, searchText.isEmpty, pill != nil {
                    // Delete 键清 pill
                    pill = nil
                    return nil
                }
                return event
            case 31:
                if hasCmd { handleOpenLink(); return nil }
                return event
            case 36:
                // Let IME confirm its candidate before handling Enter
                if let textView = event.window?.firstResponder as? NSTextView,
                   textView.hasMarkedText() {
                    return event
                }
                // ⌘⇧↩ is the one-shot "paste and destroy" shortcut, gated to
                // single-selection items that aren't pinned / favourited / in a
                // preserved group. The check runs before the hasCmd branch below
                // so shift isn't swallowed by the plain hasCmd path.
                if hasCmd, hasShift, !isMultiSelected,
                   let item = currentItem, canPasteAndDestroy(item) {
                    handlePasteAndDestroy(item: item)
                    return nil
                }
                if isMultiSelected {
                    handleMultiPaste(asPlainText: hasCmd, forceNewLine: hasShift)
                } else if hasCmd {
                    handleCmdEnter()
                } else if hasShift {
                    handlePaste(forceNewLine: true)
                } else {
                    handlePaste()
                }
                return nil
            case 44:
                // 中文输入法下 `/` 会被吞成 `、`，这里在搜索框空、无 IME 组字、
                // 无修饰键时手动把搜索框置为 `/` 触发分组过滤，绕过 IME
                if hasShift || hasCmd || hasControl { return event }
                if !isSearchFocused { return event }
                if !searchText.isEmpty { return event }
                if let textView = event.window?.firstResponder as? NSTextView,
                   textView.hasMarkedText() {
                    return event
                }
                searchText = Self.GROUP_SEARCH_PREFIX
                userTypedSlash = true
                return nil
            default:
                if hasCmd, let digit = Self.digitKeyMap[Int(event.keyCode)] {
                    handleShortcutPaste(index: digit)
                    return nil
                }
                return event
            }
        }
    }

    /// Maps macOS key codes to digit values 1~9.
    private static let digitKeyMap: [Int: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5,
        22: 6, 26: 7, 28: 8, 25: 9,
    ]

    /// 标签栏里实际显示的类型：在「有内容 + 有权限」的基础上，再去掉用户在设置里
    /// 隐藏的。用 @AppStorage 读是为了配置一改标签栏立刻重算，不用另铺通知。
    private var availableContentTypes: [ClipContentType] {
        guard !hiddenTabTypesRaw.isEmpty else { return store.availableTypes }
        let hidden = Set(hiddenTabTypesRaw.split(separator: ",").map(String.init))
        return store.availableTypes.filter { !hidden.contains($0.rawValue) }
    }

    private func switchType(_ delta: Int) {
        if secondaryRow == .types {
            switchTypeFilter(delta)
        } else {
            switchGroupFilter(delta)
        }
    }

    /// ⌃Tab 切换筛选。两个模式都直接跟着 `filterItems` 走——它就是标签栏画出来的
    /// 顺序（含用户自定义排序和隐藏），另拼一份迟早和视觉对不上。
    private func switchTypeFilter(_ delta: Int) { cycleTabFilter(delta) }

    private func switchGroupFilter(_ delta: Int) { cycleTabFilter(delta) }

    private func cycleTabFilter(_ delta: Int) {
        if let next = QuickPanelSettings.adjacentTab(in: filterItems.map(\.filter), from: selectedFilter, by: delta) {
            selectedFilter = next
        }
    }

    private func handleCommandAction(_ action: CommandAction) {
        // paste-and-destroy dismisses the whole Quick Panel instantly inside
        // its own handler. Setting `showCommandPalette = false` beforehand queues
        // a SwiftUI overlay dismiss that the subsequent panel.dismiss() then
        // forces to flush (via layoutSubtreeIfNeeded), stalling the close for
        // a frame. Skipping the state change here lets the panel go down in one
        // tick; onDismiss re-asserts the state after the fact as a safety net.
        if case .pasteAndDestroy = action {
            if let item = currentItem, canPasteAndDestroy(item) {
                handlePasteAndDestroy(item: item)
            }
            return
        }
        // Only pre-close the popover for actions that LEAVE the panel open.
        // Panel-dismissing actions (paste / cmdEnter / copy / pasteOCR) skip it:
        // setting showCommandPalette=false here queues a SwiftUI popover dismiss
        // that the handler's panel.dismiss() then force-flushes
        // (layoutSubtreeIfNeeded), stalling the close for a beat — the lag felt
        // vs. a direct Enter paste. Those handlers close the panel in one tick;
        // onDismiss re-asserts showCommandPalette afterward as a safety net.
        if !action.dismissesQuickPanel {
            showCommandPalette = false
            isSearchFocused = true
        }
        switch action {
        case .zoom:
            previewSelection()
        case .pick:
            togglePickingMode()
        case .panelSettings:
            handleDismiss()
            openSettings(category: .quickPanel)
        case .paste:
            if isMultiSelected {
                handleMultiPaste(asPlainText: false, respectAutoPaste: false)
            } else {
                handlePaste(respectAutoPaste: false)
            }
        case .pasteAndDestroy:
            break  // handled above
        case .cmdEnter:
            if isMultiSelected {
                handleMultiPaste(asPlainText: true, forceNewLine: false, respectAutoPaste: false)
            } else {
                handleCmdEnter(respectAutoPaste: false)
            }
        case .copy:
            let items = isMultiSelected ? currentItems : (currentItem.map { [$0] } ?? [])
            if !items.isEmpty { copyItemsFullFidelity(items, dismissAfterCopy: true, playSound: true) }
        case .openLink(let url, _, _):
            if let target = URL.fromLinkString(url) {
                QuickPanelWindowController.shared.dismiss()
                NSWorkspace.shared.open(target)
            }
        case .pasteEntityCode(let code):
            if let item = currentItem {
                pasteExtractedString(code, from: item)
            }
        case .retryOCR:
            if let item = currentItem, item.contentType == .image, item.imageData != nil {
                OCRTaskCoordinator.shared.retry(itemID: item.itemID)
            }
        case .pasteOCR:
            if let item = currentItem {
                pasteOCRText(for: item)
            }
        case .openInPreview:
            if let item = currentItem {
                QuickLookHelper.shared.present(item: item, reveal: previewReveal)
            }
        case .addToRelay:
            let items = isMultiSelected ? currentItems : (currentItem.map { [$0] } ?? [])
            RelayManager.shared.addToQueue(clipItems: items)
        case .split:
            if let item = currentItem { beginSplit(item) }
        case .pin:
            // Toggle lives here in the row; the action itself is a plain set/unset.
            let items = isMultiSelected ? currentItems : (currentItem.map { [$0] } ?? [])
            let shouldPin = !items.contains(where: \.isPinned)
            ActionExecutor.applyMetadata([shouldPin ? .pin : .unpin], to: items, context: modelContext)
        case .toggleSensitive:
            let items = isMultiSelected ? currentItems : (currentItem.map { [$0] } ?? [])
            let shouldMark = !items.contains(where: \.isSensitive)
            ActionExecutor.applyMetadata([shouldMark ? .markSensitive : .unmarkSensitive], to: items, context: modelContext)
        case .copyColorFormat(let format, _):
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(format, forType: .string)
            // No marker / lastChangeCount update: we want auto-capture to persist the
            // formatted color as a new history entry (or dedup/update the existing one).
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
        case .showInFinder:
            if let item = currentItem {
                // Prefer the resolved (tilde-expanded, existence-checked) path; fall
                // back to the first raw path so media file clips still reveal.
                let path = item.revealableFinderPath
                    ?? item.content.components(separatedBy: "\n").first { !$0.isEmpty }
                        .map { ($0 as NSString).expandingTildeInPath }
                if let path {
                    dismissAndRevealInFinder(path)
                }
            }
        case .edit:
            if let item = currentItem, canEdit(item) { beginEdit(item) }
        case .merge:
            if isMultiSelected, let merged = ClipMerge.merge(currentItems, in: modelContext) {
                // Load the new clip into the list before selecting it. The regular refresh
                // lands a beat later, and in between the list (minus the merged-away clips)
                // doesn't hold it — onChange(of: store.items) would move the selection to the
                // first row instead.
                ClipItemStore.refreshAllStoresNow()
                selectItem(merged.persistentModelID)
            }
        case .delete:
            handleDeleteSelected()
        case .runRule(let ruleID, _):
            let items = isMultiSelected ? currentItems : (currentItem.map { [$0] } ?? [])
            guard !items.isEmpty else { return }
            let descriptor = FetchDescriptor<AutomationRule>(
                predicate: #Predicate { $0.ruleID == ruleID }
            )
            if let rule = try? modelContext.fetch(descriptor).first {
                ActionExecutor.apply(rule, to: items, host: QuickPanelWindowController.shared, context: modelContext)
            }
        }
    }

    /// The app the panel was opened from — what "paste target is …" rule
    /// conditions compare against.
    private var pasteTargetBundleID: String? {
        QuickPanelWindowController.shared.previousApp?.bundleIdentifier
    }

    /// Manual-trigger rules visible in the ⌘K palette for this clip. Capped
    /// at 5 so a rule-heavy setup doesn't drown out built-in actions.
    /// For several clips: rules that match every one of them, minus async ones (Shortcuts /
    /// AI / OCR) — those only ever run on the first clip.
    private func manualRulesForPalette(items: [ClipItem]) -> [AutomationRule] {
        guard ProManager.AUTOMATION_ENABLED, !items.isEmpty else { return [] }
        let descriptor = FetchDescriptor<AutomationRule>(
            predicate: #Predicate { $0.enabled },
            sortBy: [SortDescriptor(\.sortOrder)]
        )
        let enabled = (try? modelContext.fetch(descriptor)) ?? []
        let filtered = enabled.filter { rule in
            rule.triggerMode == .manual
                && items.allSatisfy { rule.matches(item: $0, targetAppBundleID: pasteTargetBundleID) }
                && (items.count == 1 || !rule.actions.contains(where: \.isAsync))
        }
        return Array(filtered.prefix(5))
    }

    private func removeKeyMonitor() {
        if let monitor = keyMonitor { NSEvent.removeMonitor(monitor); keyMonitor = nil }
        if let monitor = flagsMonitor { NSEvent.removeMonitor(monitor); flagsMonitor = nil }
        OptionKeyMonitor.shared.isOptionPressed = false
    }

    /// Returns 1-based shortcut index (1~9) for the item, or nil if beyond top 9.
    private func shortcutIndex(for item: ClipItem) -> Int? {
        guard let first9 = cachedDisplayOrder.prefix(9).firstIndex(where: { $0.persistentModelID == item.persistentModelID }) else { return nil }
        return first9 + 1
    }

    private func handleShortcutPaste(index: Int) {
        let items = displayOrderItems
        guard index >= 1, index <= 9, index <= items.count else { return }
        let target = items[index - 1]
        selectItem(target.persistentModelID)
        handlePaste()
    }

    /// 置顶连续快粘：全局 ⌘N 命中时粘贴第 N 个可见项。走统一的 `dismissAndPaste`——
    /// 置顶时它会保留面板、激活目标 App 后 ⌘V、且不更新 lastUsedAt（保证 ⌘1–9 编号稳定）。
    private func pasteDigitWhilePinned(index: Int) {
        let items = displayOrderItems
        guard index >= 1, index <= 9, index <= items.count else { return }
        let item = items[index - 1]
        guard !item.isDeleted, item.modelContext != nil else { return }
        QuickPanelWindowController.shared.dismissAndPaste(item, clipboardManager: clipboardManager)
    }

    private func groupMenuItem(items: [ClipItem]) -> NativeMenuItem {
        let groupNames = Set(items.compactMap(\.groupName))
        let currentGroup = groupNames.count == 1 ? groupNames.first : nil
        var children: [NativeMenuItem] = store.sidebarCounts.byGroup.map { group in
            .item(group.name, checked: group.name == currentGroup, enabled: group.name != currentGroup) {
                assignToGroup(items: items, name: group.name)
            }
        }
        if !children.isEmpty { children.append(.separator) }
        children.append(.item(L10n.tr("action.newGroup")) { showNewGroupAlert(for: items) })
        return .submenu(L10n.tr("action.assignGroup"), children)
    }

    private func isFileBasedItem(_ item: ClipItem) -> Bool {
        item.contentType.isFileBased && !(item.contentType == .image && item.content == "[Image]")
    }

    private func isPureImage(_ item: ClipItem) -> Bool {
        item.contentType == .image && item.content == "[Image]" && item.imageData != nil
    }

    private var canPasteToFinderFolder: Bool {
        // `pasteableImageData`, not `imageData`: a video's stored poster frame must not
        // turn "paste into this Finder window" into "drop a JPEG here".
        guard let item = currentItem, item.pasteableImageData != nil else { return false }
        return isTargetFinder
    }

    private func handleMultiPaste(asPlainText: Bool, forceNewLine: Bool = false, respectAutoPaste: Bool = true) {
        let items = currentItems
        guard !items.isEmpty else { return }
        QuickPanelWindowController.shared.refreshTargetFocusIfPinned()

        if respectAutoPaste && !quickPanelAutoPaste {
            guard !forceNewLine else { return }
            copyItemsFullFidelity(items, dismissAfterCopy: true, playSound: true)
            return
        }

        // Target is Finder → special file handling
        if isTargetFinder, !asPlainText {
            handleMultiPasteToFinder(items)
            return
        }

        bumpLastUsedPreservingOrder(items)

        let previousApp = QuickPanelWindowController.shared.previousApp
        dismissAndRestoreApp { app in
            if asPlainText {
                clipboardManager.pasteMultipleAsPlainText(items, targetApp: app)
            } else {
                clipboardManager.pasteMultiple(items, forceNewLine: forceNewLine, targetApp: previousApp ?? app)
            }
        }
    }

    /// 粘贴类动作统一的「已使用」标记：bump `lastUsedAt` 让该条回到「全部」第一条，
    /// 与回车粘贴（`dismissAndPaste`）行为一致。此前 ⌘↩ 粘贴路径 / 粘贴图片 / 纯文本 /
    /// OCR / 存文件夹 都漏了这一步，用户粘完重开面板发现条目不在顶部。
    /// 置顶连续快粘时不动（列表重排会打乱 ⌘1–9 编号），同 `dismissAndPaste`。
    private func markItemUsed(_ item: ClipItem) {
        guard !QuickPanelWindowController.shared.isPinned else { return }
        item.lastUsedAt = Date()
        if let context = item.modelContext {
            ClipItemStore.saveAndNotifyLastUsed(context)
        }
    }

    /// Bump `lastUsedAt` for multiple items while preserving their current display order.
    /// `items` are expected to be in display order (top = most recently used); staggered
    /// sub-millisecond timestamps break the DESC sort tie so the top selection stays on top.
    private func bumpLastUsedPreservingOrder(_ items: [ClipItem]) {
        let now = Date()
        for (index, item) in items.enumerated() {
            item.lastUsedAt = now.addingTimeInterval(-Double(index) / 1000.0)
        }
        ClipItemStore.saveAndNotifyLastUsed(modelContext)
    }

    private func handleMultiPasteToFinder(_ items: [ClipItem]) {
        bumpLastUsedPreservingOrder(items)
        let fileItems = items.filter { isFileBasedItem($0) }
        let textItems = items.filter { !isFileBasedItem($0) && $0.content != "[Image]" }
        let imageItems = items.filter { isPureImage($0) }

        guard let folder = finderSelectedFolder(fallback: {
            // Fallback: paste as files if possible
            dismissAndRestoreApp { app in clipboardManager.pasteMultiple(items, targetApp: app) }
        }) else { return }

        // Save pure images to folder — write the verbatim original, never the thumbnail.
        for img in imageItems {
            guard let data = img.imageBytesForExport() else { continue }
            _ = clipboardManager.saveImageToFolder(data, folder: folder)
        }

        // Merge text items into one file
        if !textItems.isEmpty, fileItems.isEmpty {
            let merged = textItems.map(\.content).joined(separator: "\n")
            _ = clipboardManager.saveTextToFolder(merged, folder: folder)
        }

        // File items: paste via file URLs
        if !fileItems.isEmpty {
            let allPaths = fileItems.flatMap { $0.content.components(separatedBy: "\n").filter { !$0.isEmpty } }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            clipboardManager.writeFileURLsToPasteboard(pasteboard, paths: allPaths)
            pasteboard.markAsPasteMemoWrite()
            clipboardManager.lastChangeCount = pasteboard.changeCount
        }

        dismissAndRestoreApp { app in
            if !fileItems.isEmpty {
                clipboardManager.simulatePaste(targetApp: app)
            } else {
                // Images/texts saved to folder, just reveal in Finder
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder.path)
            }
        }
    }

    private func dismissAndRestoreApp(action: @escaping (NSRunningApplication) -> Void) {
        let appToRestore = QuickPanelWindowController.shared.previousApp
        QuickPanelWindowController.shared.dismiss()

        guard let app = appToRestore else { return }
        app.activate()
        Task { @MainActor in
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
            }
            try? await Task.sleep(for: .milliseconds(50))
            action(app)
        }
    }

    private func copyItemsToClipboard(_ items: [ClipItem], dismissAfterCopy: Bool = false, playSound: Bool = false) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let merged = items.map(\.content).joined(separator: "\n")
        pasteboard.setString(merged, forType: .string)
        pasteboard.markAsPasteMemoWrite()
        clipboardManager.lastChangeCount = pasteboard.changeCount
        bumpLastUsedPreservingOrder(items)

        if playSound {
            SoundManager.playCopy()
        }

        if dismissAfterCopy {
            QuickPanelWindowController.shared.dismiss()
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
            return
        }

        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
    }

    /// Copy one or more items to the clipboard at full fidelity — the same
    /// representations the paste path lays down (file URLs, image bytes, NSImage,
    /// rich text), minus the simulated ⌘V. This is what makes ⌘C on an image or
    /// file paste the actual image/file into the target app instead of its path.
    ///
    /// - Single item → reuse the single-clip pipeline (`writeToPasteboard`), which
    ///   knows about snapshots, file-backed images, mixed content, etc.
    /// - Multiple file-based items → write every file URL so a paste drops all files.
    /// - Any other multi-selection (text, or mixed types) → fall back to merged text,
    ///   since one clipboard can't hold several heterogeneous payloads at once.
    private func copyItemsFullFidelity(_ items: [ClipItem], dismissAfterCopy: Bool = false, playSound: Bool = false) {
        guard !items.isEmpty else { return }

        if items.count == 1 {
            clipboardManager.writeToPasteboard(items[0])
        } else if items.allSatisfy({ isFileBasedItem($0) }) {
            let paths = items.flatMap { $0.content.components(separatedBy: "\n") }
                .filter { !$0.isEmpty }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            clipboardManager.writeFileURLsToPasteboard(pasteboard, paths: paths)
            pasteboard.markAsPasteMemoWrite()
            clipboardManager.lastChangeCount = pasteboard.changeCount
        } else {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(items.map(\.content).joined(separator: "\n"), forType: .string)
            pasteboard.markAsPasteMemoWrite()
            clipboardManager.lastChangeCount = pasteboard.changeCount
        }

        bumpLastUsedPreservingOrder(items)

        if playSound {
            SoundManager.playCopy()
        }
        if dismissAfterCopy {
            QuickPanelWindowController.shared.dismiss()
        }
        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
    }

    private func handleDeleteSelected() {
        let itemsToDelete = isMultiSelected ? currentItems : (currentItem.map { [$0] } ?? [])
        deleteItems(itemsToDelete)
    }

    private func copyDebugInfo(for item: ClipItem) {
        let hexContent = item.content.utf8.map { String(format: "%02x", $0) }.joined()
        let hexTitle = (item.displayTitle ?? "").utf8.map { String(format: "%02x", $0) }.joined()
        let info = """
            [PasteMemo Debug Info]
            itemID: \(item.itemID)
            contentType: \(item.contentType.rawValue)
            content.count: \(item.content.count)
            content.hex: \(hexContent)
            content.text: \(item.content)
            displayTitle.hex: \(hexTitle)
            displayTitle.text: \(item.displayTitle ?? "nil")
            hasRichText: \(item.richTextData != nil)
            richTextType: \(item.richTextType ?? "nil")
            """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(info, forType: .string)
    }

    private func deleteItem(_ item: ClipItem) {
        deleteItems([item])
    }

    private func assignToGroup(items: [ClipItem], name: String) {
        for item in items {
            let oldGroup = item.groupName
            item.groupName = name
            ClipboardManager.shared.upsertSmartGroup(name: name, context: modelContext)
            if let oldGroup, !oldGroup.isEmpty {
                ClipboardManager.shared.decrementSmartGroup(name: oldGroup, context: modelContext)
            }
        }
        ClipItemStore.saveAndNotify(modelContext)
    }

    private func removeFromGroup(items: [ClipItem]) {
        for item in items {
            guard let name = item.groupName, !name.isEmpty else { continue }
            item.groupName = nil
            ClipboardManager.shared.decrementSmartGroup(name: name, context: modelContext)
        }
        ClipItemStore.saveAndNotify(modelContext)
    }

    private func showNewGroupAlert(for items: [ClipItem]) {
        // 搜索框的焦点状态会去抢 key，弹窗期间先放掉
        isSearchFocused = false
        let result = QuickPanelWindowController.shared.runModalAbovePanel {
            GroupEditorPanel.show()
        }
        // 编辑器关掉后键盘回到面板，焦点放回搜索框
        isSearchFocused = true
        guard let result else { return }
        let name = result.name
        let descriptor = FetchDescriptor<SmartGroup>(predicate: #Predicate { $0.name == name })
        if let existing = try? modelContext.fetch(descriptor).first {
            existing.icon = result.icon
            existing.preservesItems = result.preservesItems
        } else {
            let maxOrder = (try? modelContext.fetch(FetchDescriptor<SmartGroup>()))?.map(\.sortOrder).max() ?? -1
            let group = SmartGroup(name: result.name, icon: result.icon, sortOrder: maxOrder + 1, preservesItems: result.preservesItems)
            modelContext.insert(group)
        }
        try? modelContext.save()
        assignToGroup(items: items, name: result.name)
    }

    private func fetchEnabledRules() -> [AutomationRule] {
        let descriptor = FetchDescriptor<AutomationRule>(
            predicate: #Predicate { $0.enabled },
            sortBy: [SortDescriptor(\.sortOrder)]
        )
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    private func deleteItems(_ itemsToDelete: [ClipItem]) {
        guard !itemsToDelete.isEmpty else { return }
        let items = filteredItems
        let idsToDelete = Set(itemsToDelete.map(\.persistentModelID))
        let firstIdx = items.firstIndex { idsToDelete.contains($0.persistentModelID) }
        ClipUndoCoordinator.shared.scheduleUndoableDelete(items: itemsToDelete, context: modelContext)
        let remaining = filteredItems
        if let idx = firstIdx, !remaining.isEmpty {
            let nextIdx = min(idx, remaining.count - 1)
            let nextID = remaining[nextIdx].persistentModelID
            picks.ids = [nextID]
            picks.focus = nextID
            picks.anchor = nextID
        } else {
            let firstID = remaining.first?.persistentModelID
            picks.ids = firstID.map { [$0] } ?? []
            picks.focus = firstID
            picks.anchor = firstID
        }
    }

    private func guideRow(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).frame(width: 14)
            Text(text)
        }
    }

    private func emptyHintKey(_ key: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(.system(size: 11, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.quaternary)
            Spacer()
        }
    }

    /// ⌘O footer caption — links open, file/path clips reveal in Finder, others Quick Look.
    private var cmdOFooterLabel: String {
        guard let item = currentItem else { return L10n.tr("quick.preview") }
        if item.contentType == .link { return L10n.tr("quick.openLink") }
        if item.revealableFinderPath != nil { return L10n.tr("cmd.showInFinder") }
        return L10n.tr("quick.preview")
    }

    private func handleOpenLink() {
        guard let item = currentItem,
              let route = QuickLookHelper.shared.openRoute(for: item, reveal: previewReveal) else { return }
        switch route {
        case .link(let url):
            NSWorkspace.shared.open(url)
            handleDismiss()
        case .finder(let path):
            dismissAndRevealInFinder(path)
        case .quickLook:
            QuickLookHelper.shared.toggle(item: item, reveal: previewReveal)
        }
    }

    /// 「在 Finder 中显示」的统一出口（⌘O 底栏 / ⌘K 面板共用）：先收面板再让 Finder 选中文件。
    /// 面板不收的话，它作为浮动 key 窗口一直压在 Finder 窗口上面，Finder 虽已显示文件却
    /// 像「没到前台」；收面板走 force 路径会把焦点交还 previousApp，再由 Finder 自己抢前台。
    private func dismissAndRevealInFinder(_ path: String) {
        // ⌘K 面板对文件类条目一律列出该动作，路径可能已失效（文件删了 / 移走了）。
        // 先收面板再发现 Finder 打不开，用户看到的是「面板没了、什么都没发生」——
        // 所以先验存在性，失效就留在面板里提示，顺手把命令浮层收掉。
        guard FileManager.default.fileExists(atPath: path) else {
            showCommandPalette = false
            isSearchFocused = true
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("file.unavailable.missing"), icon: .info))
            return
        }
        handleDismiss()
        NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: URL(fileURLWithPath: path).deletingLastPathComponent().path)
    }

    private func handleDismiss() {
        HotkeyManager.shared.hideQuickPanel()
        // 浏览结束，把刚才解码图片产生的高水位脏页还给系统（后台、不卡 UI）。
        ImageCache.shared.reclaimFreedMemory()
    }

    /// 「把内容存成文件放进 Finder 当前文件夹」这组动作的总开关。
    ///
    /// 目标是 Finder **且**它的键盘焦点不在文本输入控件上时才成立：焦点在搜索框 /
    /// 重命名框里时，用户要的是把内容粘进那个框（走正常 ⌘V），而不是在文件夹里
    /// 凭空生成一个文件——只判断「目标 App 是不是 Finder」会让 Finder 搜索框粘贴
    /// 完全失效（默默建了个 .txt，搜索框里什么都没有）。
    private var isTargetFinder: Bool {
        clipboardManager.isFinderApp(QuickPanelWindowController.shared.previousApp)
            && !QuickPanelWindowController.shared.previousFocusIsTextInput
    }

    /// 访达当前文件夹。访达没响应时提示并返回 nil（面板留着，用户可以再按一次）；
    /// 其他拿不到的情况（拒绝了控制访达等）交给 `fallback`。
    private func finderSelectedFolder(fallback: () -> Void = {}) -> URL? {
        let lookup = clipboardManager.getFinderSelectedFolder(beforeConsentPrompt: {
            // 面板在 .statusBar 层级，会盖住系统授权框；置顶也收，焦点交还访达。
            QuickPanelWindowController.shared.dismiss(force: true)
        })
        switch lookup {
        case .folder(let url):
            return url
        case .consentNotGranted:
            return nil
        case .notResponding:
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("finder.notResponding"), icon: .info))
            return nil
        case .unavailable:
            fallback()
            return nil
        }
    }

    private var canSaveAttachmentToFolder: Bool {
        guard let item = currentItem,
              item.pasteableImageData != nil,
              item.contentType != .image else { return false }
        return isTargetFinder
    }

    private var canSaveTextToFolder: Bool {
        guard let item = currentItem,
              item.contentType == .text || item.contentType == .code,
              item.imageData == nil else { return false }
        return isTargetFinder
    }

    private var canSaveLinkToFolder: Bool {
        guard let item = currentItem,
              item.contentType == .link else { return false }
        return isTargetFinder
    }

    private func handleCmdEnter(respectAutoPaste: Bool = true) {
        guard let item = currentItem else { return }
        QuickPanelWindowController.shared.refreshTargetFocusIfPinned()
        // ⌘↩ 在所有条目上是同一件事：纯文本粘贴（文件类是粘贴路径），任何条目都不
        // 开链接——链接条目整条就是 URL，粘纯文本和富文本去格式是同一个语义。开链接
        // 是 ⌘K 里 `P` 那行和 ⌘O 的事。
        // File-based (including file images) → paste path
        if isFileBasedItem(item) {
            if !respectAutoPaste || quickPanelAutoPaste {
                handlePastePath()
            } else {
                copyItemToClipboardAndDismiss(item, plainTextOnly: true)
            }
        }
        // Pure text → save to folder if target is Finder
        else if canSaveTextToFolder {
            handlePasteTextToFolder()
        }
        // Text-like types → paste as plain text
        else if [.text, .code, .color, .email, .phone, .mixed, .link].contains(item.contentType) {
            if !respectAutoPaste || quickPanelAutoPaste {
                handlePlainTextPaste(item)
            } else {
                copyItemToClipboardAndDismiss(item, plainTextOnly: true)
            }
        }
    }

    private func copyItemToClipboardAndDismiss(_ item: ClipItem, plainTextOnly: Bool = false) {
        if plainTextOnly {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(item.content, forType: .string)
            pasteboard.markAsPasteMemoWrite()
            clipboardManager.lastChangeCount = pasteboard.changeCount
        } else {
            clipboardManager.writeToPasteboard(item)
        }

        item.lastUsedAt = Date()
        if let context = item.modelContext {
            ClipItemStore.saveAndNotifyLastUsed(context)
        }
        SoundManager.playCopy()
        QuickPanelWindowController.shared.dismiss()
        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
    }

    private func handlePlainTextPaste(_ item: ClipItem) {
        let appToRestore = QuickPanelWindowController.shared.previousApp
        markItemUsed(item)
        QuickPanelWindowController.shared.dismiss()

        if let app = appToRestore {
            app.activate()
            clipboardManager.pasteAsPlainText(item, targetApp: app)
        }
    }

    /// Paste the item's recognized OCR text into the frontmost app.
    ///
    /// Cached text → paste synchronously, identical to the normal Enter-paste
    /// (`dismissAndPaste`): dismiss + activate + ⌘V in one tick.
    ///
    /// Uncached (auto-OCR off / not run yet) → dismiss now so the panel goes away
    /// immediately, then recognize on demand while the target app refocuses
    /// concurrently, and paste.
    private func pasteOCRText(for item: ClipItem) {
        if let cached = item.ocrText, !cached.isEmpty {
            pasteExtractedString(cached, from: item)
            return
        }

        let appToRestore = QuickPanelWindowController.shared.previousApp
        markItemUsed(item)
        let id = item.itemID
        QuickPanelWindowController.shared.dismiss()
        appToRestore?.activate()   // refocus overlaps the on-demand OCR below
        Task { @MainActor in
            let startedAt = Date()
            guard let text = await OCRTaskCoordinator.shared.recognizeOnDemandWithProgress(itemID: id),
                  !text.isEmpty else {
                ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("detail.ocr.empty"), icon: .info))
                return
            }
            // 慢到用户已经切走时不能再盲目粘贴，判定规则见 `onDemandPasteRoute`。
            let route = OCRTaskCoordinator.onDemandPasteRoute(
                elapsed: Date().timeIntervalSince(startedAt),
                grace: Self.ocrPasteGracePeriod,
                hasTarget: appToRestore != nil,
                targetIsFrontmost: appToRestore.map {
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == $0.processIdentifier
                } ?? false
            )
            guard route == .paste, let app = appToRestore else {
                writeStringToPasteboard(text)
                ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
                return
            }
            clipboardManager.pasteAsPlainText(text, targetApp: app)
        }
    }

    /// 现场 OCR 快到这个时限内完成时，直接粘进当初记下的目标 App——用户不可能在这点
    /// 时间里切走，也不必让 `frontmostApplication` 的异步更新有机会误判成「切走了」。
    private static let ocrPasteGracePeriod: TimeInterval = 1.0

    /// 粘贴一段「来自这个条目、但不是条目全文」的文本：OCR 识别结果、内容里认出来的
    /// 提取码。时序和普通回车粘贴（`dismissAndPaste`）一致——收面板、激活目标 App、
    /// ⌘V 在同一拍里走完；没有目标 App（在主窗口里操作）就只写剪贴板。
    private func pasteExtractedString(_ text: String, from item: ClipItem) {
        let appToRestore = QuickPanelWindowController.shared.previousApp
        markItemUsed(item)
        writeStringToPasteboard(text)
        SoundManager.playPaste()
        QuickPanelWindowController.shared.dismiss()
        if let app = appToRestore {
            app.activate()
            clipboardManager.simulatePaste(targetApp: app)
        } else {
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
        }
    }

    private func writeStringToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.markAsPasteMemoWrite()
        clipboardManager.lastChangeCount = pasteboard.changeCount
    }

    private func handlePasteTextToFolder() {
        guard let item = currentItem else { return }

        guard let folder = finderSelectedFolder() else { return }

        let ext = item.resolvedFileExtension
        guard let savedURL = clipboardManager.saveTextToFolder(item.content, folder: folder, fileExtension: ext) else { return }

        let appToRestore = QuickPanelWindowController.shared.previousApp
        markItemUsed(item)
        QuickPanelWindowController.shared.dismiss()

        if let app = appToRestore {
            app.activate()
            Task { @MainActor in
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(50))
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
                }
                try? await Task.sleep(for: .milliseconds(100))
                NSWorkspace.shared.selectFile(savedURL.path, inFileViewerRootedAtPath: savedURL.deletingLastPathComponent().path)
            }
        }
    }

    private func handlePasteLinkToFolder() {
        guard let item = currentItem, item.contentType == .link else { return }
        guard let folder = finderSelectedFolder() else { return }

        let content = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let linkTitle = item.linkTitle
        let cm = clipboardManager
        let appToRestore = QuickPanelWindowController.shared.previousApp
        markItemUsed(item)
        QuickPanelWindowController.shared.dismiss()

        Task { @MainActor in
            let savedURL: URL? = await Self.saveLinkToFolder(content: content, linkTitle: linkTitle, folder: folder, clipboardManager: cm)
            guard let savedURL else { return }
            if let app = appToRestore {
                app.activate()
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(50))
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
                }
                try? await Task.sleep(for: .milliseconds(100))
                NSWorkspace.shared.selectFile(savedURL.path, inFileViewerRootedAtPath: savedURL.deletingLastPathComponent().path)
            }
        }
    }

    private static func saveLinkToFolder(content: String, linkTitle: String?, folder: URL, clipboardManager: ClipboardManager) async -> URL? {
        if content.hasPrefix("data:image/") {
            // data:image URI → decode base64, save as PNG
            guard let commaIndex = content.firstIndex(of: ",") else { return nil }
            let base64 = String(content[content.index(after: commaIndex)...])
            guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
            return clipboardManager.saveImageToFolder(data, folder: folder)
        } else if LinkMetadataFetcher.isImageURL(content) {
            // Image URL → download and save as PNG
            guard let url = URL(string: content) else { return nil }
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 10
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse,
                      httpResponse.statusCode == 200,
                      NSImage(data: data) != nil else { return nil }
                return clipboardManager.saveImageToFolder(data, folder: folder)
            } catch {
                return nil
            }
        } else {
            // Regular link → save as .webloc
            let title = linkTitle ?? (URL(string: content)?.host ?? "link")
            let safeName = String(title
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: ":", with: "_")
                .trimmingCharacters(in: .controlCharacters)
                .prefix(50))
            let fileURL = folder.appendingPathComponent("\(safeName).webloc")
            let dict: NSDictionary = ["URL": content]
            guard let data = try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0) else { return nil }
            try? data.write(to: fileURL)
            return fileURL
        }
    }

    private func handlePasteImage() {
        // Use exportable bytes — file-backed clips re-read the original from disk
        // so this stays at full resolution rather than the stored thumbnail.
        guard let item = currentItem,
              let imageData = item.imageBytesForExport(),
              let image = NSImage(data: imageData) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        // writeObjects gives the receiving app multiple representations to pick
        // from (TIFF/PNG/etc); plain setData(.tiff) skips that negotiation and
        // some targets only read PNG.
        pasteboard.writeObjects([image])
        pasteboard.markAsPasteMemoWrite()
        clipboardManager.lastChangeCount = pasteboard.changeCount
        SoundManager.playPaste()

        let appToRestore = QuickPanelWindowController.shared.previousApp
        markItemUsed(item)
        QuickPanelWindowController.shared.dismiss()

        if let app = appToRestore {
            app.activate()
            clipboardManager.simulatePaste(targetApp: app)
        }
    }

    private func handlePastePath() {
        guard let item = currentItem, isFileBasedItem(item) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.content, forType: .string)
        pasteboard.markAsPasteMemoWrite()
        clipboardManager.lastChangeCount = pasteboard.changeCount
        SoundManager.playPaste()

        let appToRestore = QuickPanelWindowController.shared.previousApp
        markItemUsed(item)
        QuickPanelWindowController.shared.dismiss()

        if let app = appToRestore {
            app.activate()
            clipboardManager.simulatePaste(targetApp: app)
        }
    }

    /// Whether the given clip qualifies for the paste-and-destroy shortcut.
    /// Mirrors the palette's `canPasteAndDestroy` gate — pinned / favourited
    /// items, and clips in a `preservesItems` group, are excluded so the
    /// one-shot delete can't swallow content the user explicitly kept.
    private func canPasteAndDestroy(_ item: ClipItem) -> Bool {
        if item.isPinned || item.isFavorite { return false }
        if let group = item.groupName, !group.isEmpty {
            let preserved = SmartGroupRetention.preservedGroupNames(in: modelContext)
            if preserved.contains(group) { return false }
        }
        return true
    }

    /// Paste the clip via the normal pipeline, then schedule an undoable delete
    /// a beat later. The delay gives the simulated ⌘V time to land in the target
    /// app (around 200–300ms in practice) before we queue deletion — undo
    /// restores the history entry but does not undo the paste itself.
    ///
    /// Dismiss is split out from the paste machinery (rather than going through
    /// `dismissAndPaste`) so the panel disappears in its own runloop tick before
    /// the `app.activate()` + simulated ⌘V chain hogs the main actor. Otherwise
    /// the panel visibly lingers for a beat while the paste is dispatched.
    private func handlePasteAndDestroy(item: ClipItem) {
        let panelController = QuickPanelWindowController.shared
        let targetApp = panelController.previousApp
        // 粘贴并销毁是一次性动作，即便置顶也关闭面板
        panelController.dismiss(force: true)

        clipboardManager.writeToPasteboard(item, targetApp: targetApp)
        item.lastUsedAt = Date()
        if let ctx = item.modelContext {
            ClipItemStore.saveAndNotifyLastUsed(ctx)
        }
        SoundManager.playPaste()
        targetApp?.activate()
        clipboardManager.simulatePaste(targetApp: targetApp)

        let modelCtx = modelContext
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(500))
            ClipUndoCoordinator.shared.scheduleUndoableDelete(items: [item], context: modelCtx)
        }
    }

    private func handlePaste(forceNewLine: Bool = false, respectAutoPaste: Bool = true) {
        guard let item = currentItem else { return }
        QuickPanelWindowController.shared.refreshTargetFocusIfPinned()
        if respectAutoPaste && !quickPanelAutoPaste {
            guard !forceNewLine else { return }
            // ⌘C / Enter-to-copy must put full-fidelity content on the clipboard
            // (file URL + NSImage for file-backed images, etc.) so a later paste
            // produces the image/file, not its path. Plain-text/path copy lives on
            // the dedicated ⌘Enter action instead.
            copyItemToClipboardAndDismiss(item)
            return
        }
        if canPasteToFinderFolder {
            handlePasteImageToFolder()
        } else if canSaveLinkToFolder {
            handlePasteLinkToFolder()
        } else if canSaveTextToFolder {
            handlePasteTextToFolder()
        } else {
            QuickPanelWindowController.shared.dismissAndPaste(
                item,
                clipboardManager: clipboardManager,
                addNewLine: forceNewLine
            )
        }
    }

    private func handlePasteImageToFolder() {
        guard let item = currentItem, item.pasteableImageData != nil else {
            // No image at all, fallback to normal paste
            if let item = currentItem {
                QuickPanelWindowController.shared.dismissAndPaste(item, clipboardManager: clipboardManager)
            }
            return
        }

        // 多选图片一次复制的条目：content 是多行路径，而 sourceImageFileURL / handlePasteImage
        // 只认第一张，走单图那套只会落下一个文件。回退也改走普通粘贴，把文件 URL 全带上。
        let isMultiFile = item.isMultiFileImage
        let fallback: () -> Void = isMultiFile
            ? { QuickPanelWindowController.shared.dismissAndPaste(item, clipboardManager: clipboardManager) }
            : handlePasteImage

        // Can't get folder, fallback to paste image
        guard let folder = finderSelectedFolder(fallback: fallback) else { return }

        // Genuine file-backed clip (Finder copy) → copy the user's original file directly,
        // preserving its exact bytes / format / metadata and its filename.
        // Raw pasteboard image (incl. our cached screenshots, content == "[Image]") → write
        // the verbatim original bytes via `imageBytesForExport()` under a clean PasteMemo_<ts>
        // name (copying our internal cache file would give it an ugly UUID filename).
        let savedURLs: [URL]
        if isMultiFile {
            savedURLs = item.content.components(separatedBy: "\n")
                .filter { !$0.isEmpty }
                .compactMap { clipboardManager.copyImageFileToFolder(sourceURL: URL(fileURLWithPath: $0), folder: folder) }
        } else if item.content != "[Image]", let sourceURL = item.sourceImageFileURL {
            savedURLs = clipboardManager.copyImageFileToFolder(sourceURL: sourceURL, folder: folder).map { [$0] } ?? []
        } else {
            savedURLs = clipboardManager.saveImageToFolder(
                item.imageBytesForExport() ?? Data(),
                folder: folder,
                preferredFilename: nil
            ).map { [$0] } ?? []
        }
        guard let savedURL = savedURLs.first else {
            // Save failed, fallback to paste image
            fallback()
            return
        }

        let appToRestore = QuickPanelWindowController.shared.previousApp
        markItemUsed(item)
        QuickPanelWindowController.shared.dismiss()

        if let app = appToRestore {
            app.activate()
            Task { @MainActor in
                for _ in 0..<20 {
                    try? await Task.sleep(for: .milliseconds(50))
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier { break }
                }
                try? await Task.sleep(for: .milliseconds(100))
                if savedURLs.count > 1 {
                    NSWorkspace.shared.activateFileViewerSelecting(savedURLs)
                } else {
                    NSWorkspace.shared.selectFile(savedURL.path, inFileViewerRootedAtPath: savedURL.deletingLastPathComponent().path)
                }
            }
        }
    }

}

struct KeyCap: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// Reports the natural height of the `/` suggestion list so its scroll container
/// can fit content while capping at `suggestionsMaxHeight`.
private struct SuggestionsHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// Pre-Liquid Glass panels need a scrollable strip. A segmented picker
/// compresses every label to fit, even when only one tab would be readable.
struct LegacyPanelTabs<Filter: Hashable>: View {
    let filterItems: [(filter: Filter, label: String)]
    @Binding var selectedFilter: Filter
    let isShelf: Bool
    @Environment(\.studioAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(filterItems, id: \.filter) { item in
                        let selected = selectedFilter == item.filter
                        Button {
                            selectedFilter = item.filter
                        } label: {
                            Text(item.label)
                                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
                                .lineLimit(1).fixedSize()
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .contentShape(Capsule())
                                .background(selected ? accent.color.opacity(0.18) : .clear, in: Capsule())
                        }
                        .buttonStyle(StudioPress())
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(item.filter)
                    }
                }
                .padding(.horizontal, isShelf ? 0 : 14)
            }
            .frame(height: 30)
            .onAppear { proxy.scrollTo(selectedFilter) }
            .onChange(of: selectedFilter) {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                    proxy.scrollTo(selectedFilter)
                }
            }
        }
    }
}

private struct DeckVisibility: ViewModifier {
    let menu: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        content.opacity(menu ? 0.82 : 1)
            .animation(reduced ? nil : .easeOut(duration: 0.17), value: menu)
    }
}

private struct PaletteTrigger: ViewModifier {
    let active: Bool
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    func body(content: Content) -> some View {
        let animate = active && enabled && !reduced
        return content.keyframeAnimator(initialValue: CGFloat(1), trigger: active) { view, scale in
            view.scaleEffect(animate ? scale : 1)
        } keyframes: { _ in
            MoveKeyframe(CGFloat(0.90))
            LinearKeyframe(CGFloat(1.06), duration: 0.12, timingCurve: .easeOut)
            LinearKeyframe(CGFloat(1), duration: 0.12, timingCurve: .easeInOut)
        }
    }
}
