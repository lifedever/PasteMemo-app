import SwiftUI
import SwiftData
import AppKit

enum SidebarFilter: Equatable {
    case all
    case pinned
    case sensitive
    case aiAgent
    /// 短信验证码。同 `.aiAgent`，是一条独立筛选维度而不是内容类型。
    case sms
    case type(ClipContentType)
    case app(String)
    case group(String)

    @MainActor
    var title: String {
        switch self {
        case .all: return L10n.tr("filter.all")
        case .pinned: return L10n.tr("filter.pinned")
        case .sensitive: return L10n.tr("filter.sensitive")
        case .aiAgent: return L10n.tr("filter.aiAgent")
        case .sms: return L10n.tr("filter.sms")
        case .type(let t): return t.label
        case .app(let name): return name.isEmpty ? L10n.tr("filter.other") : name
        case .group(let name): return name
        }
    }
}

struct MainWindowView: View {
    @EnvironmentObject var clipboardManager: ClipboardManager
    @AppStorage("settingsAccent") private var accent = SettingsAccent.orange
    @Environment(\.colorScheme) private var scheme

    private var activeInk: Color { accent.ink(dark: scheme == .dark) }
    private var sidebarInk: Color { .pm(scheme == .dark ? 0xbdbcc3 : 0x65656e) }

    @Environment(\.modelContext) private var modelContext
    @State private var store = ClipItemStore()
    static let defaultSize = NSSize(width: 1024, height: 624)
    static let minimumSize = NSSize(width: 800, height: 500)

    static func configure(_ window: NSWindow) {
        window.toolbarStyle = .unified
        // This toolbar only positions the traffic lights. Automatic mode can reserve
        // 66 pt for labels, swallowing clicks on the entire 61 pt split-view header.
        let toolbar = NSToolbar(identifier: "MainTrafficLights")
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.level = UserDefaults.standard.bool(forKey: "alwaysOnTop") ? .floating : .normal
        window.contentMinSize = minimumSize
    }

    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsSidebar = true
    @Namespace private var sidebarSelection
    @State private var picking = false
    @State private var searchText = ""
    @State private var selectedFilter: SidebarFilter = .all
    @State private var selectedItems: Set<ClipItem.ID> = []
    @State private var typeOrder: [ClipContentType] = ClipContentType.visibleCases
    @State private var draggingType: ClipContentType?
    @State private var draggingGroup: String?

    private var selectedItem: ClipItem? {
        guard selectedItems.count == 1, let id = selectedItems.first else { return nil }
        return store.items.first { $0.persistentModelID == id }
    }
    // 诊断(issue #66):随主窗口一起存活/销毁,deinit 即视图被拆。
    @StateObject private var lifecycleProbe = WindowLifecycleProbe("MainWindow")
    @State private var showDeleteConfirm = false
    @State private var isClearing = false
    @State private var clearTitle = ""
    @State private var clearProgress: Double = 0
    @State private var clearProgressText = ""
    @State private var keyMonitor: Any?
    @State private var previewReveal = PreviewReveal()
    @State private var zoomReveal = PreviewReveal()
    @State private var zooming = false
    @State private var editor = MainClipEditor()
    @State private var flagsMonitor: Any?
    @State private var scrollTarget: ClipItem.ID?
    @State private var showCommandPalette = false
    @State private var cachedGroupedItems: [GroupedItem<ClipItem>] = []
    @State private var cachedHistoryRows: [ClipHistoryListBuilder.Row] = []
    @State private var cachedHistoryRowIndexByID: [PersistentIdentifier: Int] = [:]
    @State private var cachedHistoryItemMap: [PersistentIdentifier: ClipItem] = [:]
    @State private var cachedVisualOrderedItems: [ClipItem] = []
    @AppStorage("hideDockIcon") private var hideDockIcon = false
    @AppStorage("alwaysOnTop") private var alwaysOnTop = false

    private var sourceApps: [String] { store.sourceApps }

    private func bundleIDForApp(_ appName: String) -> String? {
        store.sourceAppBundleIDs[appName]
    }

    private var filteredItems: [ClipItem] { store.items.filter { !$0.isDeleted } }

    private func rebuildHistoryCache() {
        // 主界面滚动时如果每次 body 重算都重新分组/建索引，会比 quick panel 明显更卡。
        // 这里把历史列表需要的派生数据一次性缓存，后续滚动只读缓存结果。
        cachedGroupedItems = groupItemsByTime(filteredItems)
        cachedHistoryRows = ClipHistoryListBuilder.makeRows(from: cachedGroupedItems)
        cachedHistoryRowIndexByID = ClipHistoryListBuilder.rowIndexByItemID(rows: cachedHistoryRows)
        cachedVisualOrderedItems = cachedGroupedItems.flatMap(\.items)
        cachedHistoryItemMap = Dictionary(cachedVisualOrderedItems.map { ($0.persistentModelID, $0) }, uniquingKeysWith: { _, last in last })
    }

    var body: some View {
        // Each HSplitView column has its own hosting view and inherits the
        // title bar inset again. Our 61 pt headers already clear the traffic lights.
        HSplitView {
            if showsSidebar {
                sidebar
                    .frame(minWidth: 160, idealWidth: 191, maxWidth: 220)
                    .background {
                        SettingsBackdrop()
                        LinearGradient(colors: [
                            accent.color.opacity(scheme == .dark ? 0.09 : 0.055),
                            .clear,
                            accent.color.opacity(0.035)
                        ], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .background(Color.pm(scheme == .dark ? 0x212127 : 0xf5f5fc).opacity(0.64))
                    }
                    .ignoresSafeArea(.container, edges: .top)
            }
            historyColumn
                .frame(minWidth: 250, idealWidth: 318, maxWidth: 450)
                .background(MainSplitSizing(showsSidebar: showsSidebar))
                .ignoresSafeArea(.container, edges: .top)
            VStack(spacing: 0) {
                if selectedItem == nil {
                    HStack(spacing: 8) {
                        MainWindowControls(clipboardManager: clipboardManager)
                        if selectedItems.count > 1 { MainPaletteButton(presented: $showCommandPalette) }
                    }
                        .padding(.horizontal, 22)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .frame(height: 61)
                        .background(WindowDragArea())
                }
                detailView
            }
            .frame(minWidth: 270, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.pm(scheme == .dark ? 0x232325 : 0xfcfcfd))
            .layoutPriority(1)
            .ignoresSafeArea(.container, edges: .top)
        }
        .blur(radius: zooming ? 10 : 0)
        .allowsHitTesting(!zooming)
        .accessibilityHidden(zooming)
        .overlay {
            if zooming, let item = selectedItem, !item.isGone {
                ClipZoomOverlay(item: item, previewReveal: zoomReveal, searchText: searchText,
                                closeZoom: { zooming = false }, onOpenInFinder: {})
            }
        }
        .environment(\.studioAccent, accent)
        .tint(accent.color)
        .modifier(StudioEntrance(elastic: true))
        .onChange(of: selectedFilter) {
            picking = false
            selectedItems.removeAll()
            selectionAnchor = nil
            syncStoreFilter()
        }
        .onChange(of: searchText) {
            selectedItems.removeAll()
            selectionAnchor = nil
            store.searchText = searchText
        }
        .onChange(of: store.items) {
            rebuildHistoryCache()
            selectedItems.formIntersection(cachedHistoryItemMap.keys)
        }
        .onChange(of: showCommandPalette) { syncMainPalette() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { notice in
            if showCommandPalette, (notice.object as? NSWindow)?.identifier?.rawValue == "main" {
                syncMainPalette()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notice in
            guard (notice.object as? NSWindow)?.identifier?.rawValue == "main" else { return }
            showCommandPalette = false
            zooming = false
            CommandPalettePanel.mainWindow.hide(animated: false)
        }
        .onChange(of: selectedItems) {
            zooming = false
            showCommandPalette = false
            if editor.itemID != selectedItem?.itemID { editor.cancel() }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("clearSelection"))) { _ in
            selectedItems.removeAll()
            selectionAnchor = nil
        }
        .onAppear {
            store.sortPinnedFirst = true
            store.isActive = true
            store.configure(modelContext: modelContext)
            rebuildHistoryCache()
            if alwaysOnTop {
                DispatchQueue.main.async {
                    for window in NSApp.windows where window.canBecomeMain {
                        window.level = .floating
                    }
                }
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                guard let window = event.window, window.identifier?.rawValue == "main", window.canBecomeMain,
                      !HotkeyManager.shared.isQuickPanelVisible else { return event }

                if zooming {
                    switch ClipZoomKey(event) {
                    case .close: zooming = false
                    case .open:
                        if let item = selectedItem { openSelection(item) }
                    case .actions:
                        zooming = false
                        showCommandPalette = true
                    case .consume: break
                    case .passthrough: return event
                    }
                    return nil
                }
                let firstResponder = window.firstResponder
                let isSearchFieldEditing: Bool = {
                    guard let textView = firstResponder as? NSTextView else { return false }
                    return textView.delegate is NSSearchField || textView.delegate is NSTextField
                }()

                // Check if an editable text view has focus (e.g. NativeTextView in edit mode)
                let isEditableTextViewActive: Bool = {
                    guard let textView = firstResponder as? NSTextView else { return false }
                    return textView.isEditable
                }()

                // When command palette is shown, only handle Cmd+K toggle, let palette handle the rest
                if showCommandPalette {
                    if event.keyCode == 40, event.modifierFlags.contains(.command) {
                        showCommandPalette = false
                        return nil
                    }
                    return event
                }

                if editor.itemID != nil { return event }

                // Arrow Down (125) / Arrow Up (126): list navigation
                if event.keyCode == 125 || event.keyCode == 126, !isEditableTextViewActive {
                    let direction: MoveDirection = event.keyCode == 125 ? .down : .up
                    let hasShift = event.modifierFlags.contains(.shift)
                    moveSelection(direction: direction, extendSelection: hasShift)
                    return nil
                }

                // Check if any text/web view has selected text
                let hasTextSelection: Bool = {
                    guard let r = firstResponder else { return false }
                    if let textView = r as? NSTextView {
                        return textView.selectedRange().length > 0
                    }
                    // WebView: assume it has selection if focused (can't easily check)
                    let className = String(describing: type(of: r))
                    if className.contains("Web") || className.contains("WK") { return true }
                    return false
                }()

                // Cmd+C: copy selected text if any, otherwise copy whole item
                if event.keyCode == 8, event.modifierFlags.contains(.command) {
                    if hasTextSelection { return event }  // let system handle
                    guard !isSearchFieldEditing, !selectedItems.isEmpty else { return event }
                    if selectedItems.count > 1 {
                        copySelectedToClipboard()
                    } else if let item = store.items.first(where: { selectedItems.contains($0.persistentModelID) }) {
                        copyToClipboard(item)
                    }
                    return nil
                }

                // Cmd+F: focus search field
                if event.keyCode == 3, event.modifierFlags.contains(.command) {
                    searchFocused = true
                    return nil
                }

                // Cmd+K: command palette
                if event.keyCode == 40, event.modifierFlags.contains(.command), !selectedItems.isEmpty {
                    showCommandPalette.toggle()
                    return nil
                }

                guard !isSearchFieldEditing, !isEditableTextViewActive else { return event }

                // Delete key
                if event.keyCode == 51, !selectedItems.isEmpty {
                    deleteSelectedItems()
                    return nil
                }
                if let item = selectedItem {
                    let flags = event.modifierFlags.intersection([.command, .control, .shift])
                    if event.keyCode == 49, flags.isEmpty {
                        if !event.isARepeat { handleMainCommandAction(.zoom, item: item) }
                        return nil
                    }
                    if flags == .command {
                        switch event.keyCode {
                        case 31:
                            if !event.isARepeat { openSelection(item) }
                            return nil
                        case 14 where item.isEditableText && !hasTextSelection:
                            if !event.isARepeat { editor.begin(item) }
                            return nil
                        default: break
                        }
                    }
                }
                // Cmd+A: select all
                if event.keyCode == 0, event.modifierFlags.contains(.command) {
                    selectedItems = Set(filteredItems.map(\.persistentModelID))
                    return nil
                }
                return event
            }
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                guard let window = event.window, window.identifier?.rawValue == "main", window.canBecomeMain,
                      !HotkeyManager.shared.isQuickPanelVisible else { return event }
                OptionKeyMonitor.shared.isOptionPressed = event.modifierFlags.contains(.option)
                return event
            }
        }
        .onDisappear {
            zooming = false
            showCommandPalette = false
            CommandPalettePanel.mainWindow.hide(animated: false)
            editor.cancel()
            if let monitor = keyMonitor {
                NSEvent.removeMonitor(monitor)
                keyMonitor = nil
            }
            if let monitor = flagsMonitor {
                NSEvent.removeMonitor(monitor)
                flagsMonitor = nil
            }
            previewReveal.itemID = nil
            OptionKeyMonitor.shared.isOptionPressed = false
            // 关闭主窗口时归还浏览历史产生的解码脏页（与快捷面板 dismiss 保持一致）
            ImageCache.shared.reclaimFreedMemory()
        }
        .localized()
        .sheet(isPresented: $isClearing) {
            VStack(spacing: 16) {
                Text(clearTitle)
                    .font(.headline)
                ProgressView(value: clearProgress, total: 1.0)
                    .progressViewStyle(.linear)
                Text(clearProgressText)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(30)
            .frame(width: 300)
            .interactiveDismissDisabled()
        }
        .alert(L10n.tr("action.clearAll"), isPresented: $showDeleteConfirm) {
            Button(L10n.tr("action.delete"), role: .destructive) {
                let descriptor = FetchDescriptor<ClipItem>(
                    predicate: #Predicate { !$0.isPinned }
                )
                if let items = try? modelContext.fetch(descriptor) {
                    let preserved = SmartGroupRetention.preservedGroupNames(in: modelContext)
                    let deletable = SmartGroupRetention.filterDeletableItems(items, preservedGroupNames: preserved)
                    runBulkClear(title: L10n.tr("action.clearAll"), items: deletable)
                }
            }
            Button(L10n.tr("action.cancel"), role: .cancel) {}
        } message: {
            Text(L10n.tr("action.clearConfirm"))
        }
    }

    private var sidebarToggle: some View {
        StudioIcon(symbol: "sidebar.left", title: L10n.tr("studio.sidebar"), size: 28) {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.19)) { showsSidebar.toggle() }
        }
    }

    private var historyColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if !showsSidebar {
                    Color.clear.frame(width: 74)
                    sidebarToggle
                }
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(L10n.tr("settings.sample.search"), text: $searchText)
                        .accessibilityLabel(L10n.tr("search.placeholder"))
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                    if !searchText.isEmpty {
                        StudioIcon(symbol: "xmark.circle.fill", title: L10n.tr("quick.close"), size: 18) {
                            searchText = ""
                        }
                    }
                }
                .font(.system(size: 14))
                .padding(.horizontal, 5)
                .frame(height: 34)
                sourceFilter
            }
            .padding(.horizontal, 14)
            .frame(height: 61)
            .background(WindowDragArea())
            clipListView
                .overlay(alignment: .bottom) {
                    HStack(spacing: 8) {
                        Text("\(selectedFilter.title) · \(store.totalCount) \(L10n.tr("stats.clips"))")
                            .lineLimit(1).font(.system(size: 11.5)).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).frame(height: 36)
                            .modifier(GlassSurface(shape: Capsule()))
                        Spacer(minLength: 0)
                        HStack(spacing: 2) {
                            StudioIcon(symbol: "checklist", title: L10n.tr("studio.select"), active: picking, size: 30) {
                                picking.toggle()
                                lastClickedID = nil
                            }
                            StudioIcon(symbol: "trash", title: L10n.tr("action.clearAll"), size: 30) { showDeleteConfirm = true }
                        }
                        .padding(3)
                        .modifier(GlassSurface(shape: Capsule()))
                    }
                    .padding(12)
                }
        }
        .background {
            SettingsBackdrop()
            Color.pm(scheme == .dark ? 0x1a191d : 0xfaf9f9).opacity(0.84)
        }
    }

    private var sourceFilter: some View {
        Menu {
            Button(L10n.tr("filter.all")) { selectedFilter = .all }
            Divider()
            ForEach(sourceApps, id: \.self) { name in
                let label = name.isEmpty ? L10n.tr("filter.other") : name
                Button { selectedFilter = .app(name) } label: {
                    if selectedFilter == .app(name) { Label(label, systemImage: "checkmark") }
                    else { Text(label) }
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.86))
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .frame(width: 32, height: 32)
        .modifier(GlassSurface(shape: Circle()))
        .accessibilityLabel(L10n.tr("studio.source")).help(L10n.tr("studio.source"))
    }

    // MARK: - Sidebar

    private func syncStoreFilter() {
        store.pinnedOnly = false
        store.sensitiveOnly = false
        store.aiAgentOnly = false
        store.smsOnly = false
        store.filterType = nil
        store.sourceApp = nil
        store.groupName = nil
        switch selectedFilter {
        case .all: break
        case .pinned: store.pinnedOnly = true
        case .sensitive: store.sensitiveOnly = true
        case .aiAgent: store.aiAgentOnly = true
        case .sms: store.smsOnly = true
        case .type(let t): store.filterType = t
        case .app(let name):
            store.sourceApp = name.isEmpty ? .unknown : .named(name)
        case .group(let name):
            store.groupName = name
        }
        store.applyFilters()
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                sidebarToggle
            }
            .padding(.trailing, 12)
            .frame(height: 61).background(WindowDragArea())
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    Group {
                        sidebarRow(L10n.tr("filter.all"), icon: "tray.full", badge: store.sidebarCounts.all, isActive: selectedFilter == .all) {
                            selectedFilter = .all
                        }

                        let pinCount = store.sidebarCounts.pinned
                        if pinCount > 0 {
                            sidebarRow(L10n.tr("filter.pinned"), icon: "pin", badge: pinCount, isActive: selectedFilter == .pinned) {
                                selectedFilter = .pinned
                            }
                        }

                        let aiAgentCount = store.sidebarCounts.aiAgent
                        if aiAgentCount > 0 {
                            sidebarRow(L10n.tr("filter.aiAgent"), icon: "sparkles", badge: aiAgentCount, isActive: selectedFilter == .aiAgent) {
                                selectedFilter = .aiAgent
                            }
                        }

                        let smsCount = store.sidebarCounts.sms
                        if smsCount > 0 {
                            sidebarRow(L10n.tr("filter.sms"), icon: "message", badge: smsCount, isActive: selectedFilter == .sms) {
                                selectedFilter = .sms
                            }
                        }

                        let sensitiveCount = store.sidebarCounts.sensitive
                        if sensitiveCount > 0 {
                            sidebarRow(L10n.tr("filter.sensitive"), icon: "lock.shield", badge: sensitiveCount, isActive: selectedFilter == .sensitive) {
                                selectedFilter = .sensitive
                            }
                        }
                    }

                    sidebarHeading("filter.types")
                    Group {
                        ForEach(typeOrder, id: \.self) { type in
                            let count = store.sidebarCounts.byType[type] ?? 0
                            if count > 0 {
                                sidebarRow(type.label, icon: type.studioIcon, badge: count, isActive: selectedFilter == .type(type)) {
                                    selectedFilter = .type(type)
                                }
                                .nativeContextMenuMonitor {
                                    [.item(L10n.tr("action.clearScope.type"), destructive: true) { clearItems(inScope: .type(type)) }]
                                }
                                .onDrag {
                                    draggingType = type
                                    return NSItemProvider(object: type.rawValue as NSString)
                                }
                                .onDrop(of: [.text], delegate: TypeDropDelegate(
                                    target: type,
                                    dragging: $draggingType,
                                    types: $typeOrder
                                ))
                            }
                        }
                    }

                    HStack {
                        sidebarHeading("filter.groups")
                        Spacer()
                        StudioIcon(symbol: "plus", title: L10n.tr("action.newGroup"), size: 25) {
                            showNewGroupAlert(for: [])
                        }
                    }.padding(.trailing, 6)
                    if !store.sidebarCounts.byGroup.isEmpty {
                        Group {
                            ForEach(Array(store.sidebarCounts.byGroup.enumerated()), id: \.element.name) { index, group in
                                sidebarRow(group.name, icon: group.icon, groupIndex: index, badge: group.count, showsPreservedBadge: group.preservesItems, isActive: selectedFilter == .group(group.name)) {
                                    selectedFilter = .group(group.name)
                                }
                                .nativeContextMenuMonitor {
                                    [
                                        .item(L10n.tr("action.editGroup")) { editGroup(name: group.name) },
                                        .item(L10n.tr("action.changeIcon")) { changeGroupIcon(name: group.name) },
                                        .separator,
                                        .item(L10n.tr("action.clearScope.group"), destructive: true, enabled: !group.preservesItems) {
                                            clearItems(inScope: .group(group.name))
                                        },
                                        .item(L10n.tr("action.deleteGroup"), destructive: true) {
                                            let alert = NSAlert()
                                            alert.messageText = L10n.tr("action.deleteGroup")
                                            alert.informativeText = L10n.tr("action.deleteGroupConfirm", group.name)
                                            alert.alertStyle = .warning
                                            alert.addButton(withTitle: L10n.tr("action.delete"))
                                            alert.addButton(withTitle: L10n.tr("action.cancel"))
                                            guard alert.runModal() == .alertFirstButtonReturn else { return }
                                            if selectedFilter == .group(group.name) {
                                                selectedFilter = .all
                                            }
                                            AppMenuActions.deleteGroup(name: group.name, context: modelContext)
                                        },
                                    ]
                                }
                                .onDrag {
                                    draggingGroup = group.name
                                    return NSItemProvider(object: group.name as NSString)
                                }
                                .onDrop(of: [.text], delegate: GroupDropDelegate(
                                    target: group.name,
                                    dragging: $draggingGroup,
                                    store: store,
                                    modelContext: modelContext
                                ))
                            }
                        }
                    }

                    sidebarHeading("filter.apps")
                    Group {
                        ForEach(sourceApps, id: \.self) { appName in
                            let isUnknown = appName.isEmpty
                            let count = store.sidebarCounts.byApp[isUnknown ? nil : appName] ?? 0
                            let displayName = isUnknown ? L10n.tr("filter.other") : appName
                            appSidebarRow(displayName, badge: count, isActive: selectedFilter == .app(appName)) {
                                selectedFilter = .app(appName)
                            }
                            .nativeContextMenuMonitor {
                                [.item(L10n.tr("action.clearScope.app"), destructive: true) { clearItems(inScope: .app(appName)) }]
                            }
                        }
                    }
                }
                .padding(.horizontal, 11)
                .padding(.bottom, 8)
            }
            HStack(spacing: 9) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 35, height: 35)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "PasteMemo").font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 6) {
                        Circle().fill(clipboardManager.isPaused ? Color.secondary : .green)
                            .frame(width: 6, height: 6)
                        Text(L10n.tr(clipboardManager.isPaused ? "settings.paused" : "settings.recording"))
                            .font(.system(size: 11.5)).foregroundStyle(.secondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                StudioIcon(symbol: "gearshape", title: L10n.tr("menu.settings"), size: 26) {
                    AppAction.shared.openSettings?()
                }
            }
            .padding(.horizontal, 13)
            .frame(height: 52)
            .background(.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 17))
            .padding(8)
        }
    }

    private func sidebarHeading(_ title: String) -> some View {
        Text(L10n.tr(title)).font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.secondary).padding(.horizontal, 7)
            .frame(height: 25).padding(.top, 8)
    }

    private func appSidebarRow(_ appName: String, badge: Int = 0, isActive: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            if let icon = appIcon(forBundleID: bundleIDForApp(appName), name: appName) {
                Image(nsImage: icon)
                    .renderingMode(.original)
                    .resizable()
                    .frame(width: 16, height: 16)
            } else {
                Image(systemName: "app")
                    .foregroundStyle(isActive ? activeInk : sidebarInk)
                    .frame(width: 16)
            }
            Text(appName)
                .font(.system(size: 13.5, weight: isActive ? .semibold : .regular))
                .foregroundStyle(.primary)
            Spacer()
            if badge > 0 {
                Text("\(badge)")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .foregroundStyle(isActive ? activeInk : sidebarInk)
                    .background(
                        isActive
                            ? accent.color.opacity(0.1)
                            : Color.clear,
                        in: Capsule()
                    )
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 32)
        .background {
            if isActive {
                StudioSelection(accent: accent, radius: 12, glass: true)
                    .matchedGeometryEffect(id: "category", in: sidebarSelection)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.31, bounce: 0.09), value: isActive)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { action() }
    }

    private func sidebarRow(_ title: String, icon: String, groupIndex: Int? = nil, badge: Int = 0, showsPreservedBadge: Bool = false, isActive: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            if let groupIndex, icon == "folder" {
                StudioGroupDot(index: groupIndex).frame(width: 18)
            } else {
                StudioGlyph(symbol: icon, size: 14)
                    .foregroundStyle(isActive ? activeInk : sidebarInk)
                    .frame(width: 18)
            }
            Text(title)
                .font(.system(size: 13.5, weight: isActive ? .semibold : .regular))
                .foregroundStyle(.primary)
            if showsPreservedBadge {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isActive ? activeInk : sidebarInk)
                    .help(L10n.tr("group.preserveItems.badge"))
            }
            Spacer()
            if badge > 0 {
                Text("\(badge)")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .foregroundStyle(isActive ? activeInk : sidebarInk)
                    .background(
                        isActive
                            ? accent.color.opacity(0.1)
                            : Color.clear,
                        in: Capsule()
                    )
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 32)
        .background {
            if isActive {
                StudioSelection(accent: accent, radius: 12, glass: true)
                    .matchedGeometryEffect(id: "category", in: sidebarSelection)
            }
        }
        .animation(reduceMotion ? nil : .spring(duration: 0.31, bounce: 0.09), value: isActive)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { action() }
    }

    // MARK: - Clip List

    private var groupedFilteredItems: [GroupedItem<ClipItem>] {
        cachedGroupedItems
    }

    private var historyRows: [ClipHistoryListBuilder.Row] {
        cachedHistoryRows
    }

    private var historyRowIndexByID: [PersistentIdentifier: Int] {
        cachedHistoryRowIndexByID
    }

    private var historyItemMap: [PersistentIdentifier: ClipItem] {
        cachedHistoryItemMap
    }

    /// Items in visual display order (matching grouped section rendering)
    private var visualOrderedItems: [ClipItem] {
        cachedVisualOrderedItems
    }

    private var clipListView: some View {
        NativeClipHistoryList(
            rows: historyRows,
            rowIndexByItemID: historyRowIndexByID,
            itemsByID: historyItemMap,
            canLoadMore: store.hasMore,
            selectedItemIDs: selectedItems,
            focusedItemID: navigationCursor ?? selectedItems.first,
            scrollTargetID: scrollTarget,
            showCommandPalette: false,
            allowMultipleSelection: true,
            scrollAlignment: .center,
            itemRowHeight: 54,
            headerRowHeight: 28,
            onItemTap: { id in
                guard let item = historyItemMap[id] else { return }
                handleRowClick(item)
            },
            onItemRightClick: { id in
                if !selectedItems.contains(id) {
                    selectedItems = [id]
                    navigationCursor = id
                    selectionAnchor = id
                }
            },
            onCommandPaletteDismiss: {},
            onLoadMore: {
                store.loadMore()
            },
            rowContent: { item, isSelected in
                mainListRowContent(item: item, isSelected: isSelected)
            },
            headerContent: { group in
                Text(group.label)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 2)
            },
            contextMenu: { item in
                mainListMenuItems(item: item)
            },
            commandPaletteContent: { _ in EmptyView() },
            bottomClearance: PanelChrome.clearance
        )
        .onChange(of: scrollTarget) { _, target in
            guard target != nil else { return }
            // 只把 scrollTarget 当成一次性脉冲使用，交给原生列表消费后立即清掉。
            DispatchQueue.main.async {
                scrollTarget = nil
            }
        }

    }

    private func mainListRowContent(item: ClipItem, isSelected: Bool) -> some View {
        ClipItemListRow(
            item: item,
            isSelected: isSelected,
            groupIcon: store.sidebarCounts.byGroup.first { $0.name == item.groupName }?.icon,
            searchText: searchText
        )
            .padding(.horizontal, 10)
            .frame(height: 52)
            .background(HistorySelection(selected: isSelected))
            .padding(.horizontal, 9)
            .padding(.vertical, 1)
            .modifier(StudioTint())
    }

    /// Right-click menu for a list row (AppKit `NSMenu`, see `NativeMenu.swift`).
    private func mainListMenuItems(item: ClipItem) -> [NativeMenuItem] {
        guard !item.isDeleted else { return [] }
        let multi = selectedItems.contains(item.persistentModelID) && selectedItems.count > 1
        let targetItems = multi ? selectedClipItems : [item]
        var menu: [NativeMenuItem] = []
        menu.append(.item(L10n.tr("action.mergeCopy")) {
            if multi { copySelectedToClipboard() } else { copyToClipboard(item) }
        })
        let hasPinned = targetItems.contains(where: \.isPinned)
        menu.append(.item((multi ? hasPinned : item.isPinned) ? L10n.tr("action.unpin") : L10n.tr("action.pin")) {
            let pin = multi ? !hasPinned : !item.isPinned
            ActionExecutor.applyMetadata([pin ? .pin : .unpin], to: targetItems, context: modelContext)
        })
        let hasSensitive = targetItems.contains(where: \.isSensitive)
        menu.append(.item((multi ? hasSensitive : item.isSensitive) ? L10n.tr("sensitive.unmarkSensitive") : L10n.tr("sensitive.markSensitive")) {
            let mark = multi ? !hasSensitive : !item.isSensitive
            ActionExecutor.applyMetadata([mark ? .markSensitive : .unmarkSensitive], to: targetItems, context: modelContext)
        })
        if !multi, item.isEditableText {
            menu.append(.item(L10n.tr("action.edit")) { editor.begin(item) })
        }
        if multi, ClipMerge.canMerge(targetItems) {
            menu.append(.item(L10n.tr("action.merge")) { mergeSelectedItems() })
        }
        if !multi, ClipSplit.canSplit(item) {
            menu.append(.item(L10n.tr("action.split")) { beginSplit(item) })
        }
        if ProManager.AUTOMATION_ENABLED {
            let applicableRules = fetchEnabledAutomationRules()
                .filter { $0.canRunManually(on: targetItems) }
            if !applicableRules.isEmpty {
                menu.append(.separator)
                menu.append(.submenu(L10n.tr("cmd.automation"), applicableRules.map { rule in
                    .item(rule.isBuiltIn ? L10n.tr(rule.name) : rule.name) { applyAutomationRule(rule, to: item) }
                }))
            }
        }
        menu.append(.separator)
        let groupNames = Set(targetItems.compactMap(\.groupName))
        let currentGroup = groupNames.count == 1 ? groupNames.first : nil
        var groupChildren: [NativeMenuItem] = store.sidebarCounts.byGroup.map { group in
            .item(group.name, checked: group.name == currentGroup, enabled: group.name != currentGroup) {
                assignToGroup(items: targetItems, name: group.name)
            }
        }
        if !groupChildren.isEmpty { groupChildren.append(.separator) }
        groupChildren.append(.item(L10n.tr("action.newGroup")) { showNewGroupAlert(for: targetItems) })
        menu.append(.submenu(L10n.tr("action.assignGroup"), groupChildren))
        if targetItems.contains(where: { $0.groupName != nil }) {
            menu.append(.item(L10n.tr("action.removeFromGroup")) { removeFromGroup(items: targetItems) })
        }
        menu.append(.separator)
        if multi {
            menu.append(.item(L10n.tr("relay.addToQueue")) { RelayManager.shared.addToQueue(clipItems: selectedClipItems) })
        } else if !item.content.isEmpty || item.imageData != nil {
            menu.append(.item(L10n.tr("relay.addToQueue")) { RelayManager.shared.addToQueue(clipItems: [item]) })
        }
        menu.append(.separator)
        menu.append(.item(L10n.tr("action.delete"), destructive: true) {
            if !selectedItems.contains(item.persistentModelID) {
                selectedItems = [item.persistentModelID]
            }
            deleteSelectedItems()
        })
        return menu
    }

    private func handleRowClick(_ item: ClipItem) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        let id = item.persistentModelID
        let now = Date()

        // 双击复制：检测到 0.3s 内同行二次点击，先把 click 1 改动的选中态还原回去
        // （避免 detail pane 闪一下又变化），再按右键菜单"复制"的语义执行——
        // 多选包含当前行就合并复制，否则单条复制。单击响应不延迟。
        if !picking, lastClickedID == id, now.timeIntervalSince(lastClickTime) < 0.3 {
            if let snap = preClickSnapshot {
                selectedItems = snap.selected
                selectionAnchor = snap.anchor
                navigationCursor = snap.cursor
            }
            if selectedItems.contains(id), selectedItems.count > 1 {
                copySelectedToClipboard()
            } else {
                copyToClipboard(item)
            }
            lastClickedID = nil
            lastClickTime = .distantPast
            preClickSnapshot = nil
            return
        }

        // 在改动选中态前保存快照，留给紧随其后的可能双击还原。
        preClickSnapshot = (selectedItems, selectionAnchor, navigationCursor)

        let previousCursor = navigationCursor
        navigationCursor = id

        if flags.contains(.command) || (picking && !flags.contains(.shift)) {
            // Cmd+Click: toggle this item in selection
            if selectedItems.contains(id) {
                selectedItems.remove(id)
                if selectionAnchor == id {
                    selectionAnchor = previousCursor == id ? nil : previousCursor
                }
            } else {
                selectedItems.insert(id)
                selectionAnchor = selectionAnchor ?? id
            }
        } else if flags.contains(.shift) {
            // Shift+Click: range select
            let items = visualOrderedItems
            let anchor = ClipHistorySelectionHelper.resolvedAnchor(
                existingAnchor: selectionAnchor,
                focusedID: previousCursor,
                fallbackSelectedID: selectedItems.first,
                targetID: id
            )
            guard let selection = ClipHistorySelectionHelper.rangeSelection(
                orderedIDs: items.map(\.persistentModelID),
                anchorID: anchor,
                targetID: id
            ) else {
                selectedItems = [id]
                selectionAnchor = id
                lastClickedID = id
                lastClickTime = now
                return
            }
            selectedItems = selection
            selectionAnchor = anchor
        } else {
            if selectedItems == [id] {
                selectedItems.removeAll()
                selectionAnchor = nil
            } else {
                selectedItems = [id]
                selectionAnchor = id
            }
        }

        lastClickedID = id
        lastClickTime = now
    }

    private enum MoveDirection { case up, down }

    @State private var navigationCursor: ClipItem.ID?
    @State private var selectionAnchor: ClipItem.ID?
    @State private var lastClickedID: ClipItem.ID?
    @State private var lastClickTime: Date = .distantPast
    @State private var preClickSnapshot: (selected: Set<ClipItem.ID>, anchor: ClipItem.ID?, cursor: ClipItem.ID?)?

    private func moveSelection(direction: MoveDirection, extendSelection: Bool = false) {
        let items = visualOrderedItems
        guard !items.isEmpty else { return }

        let cursorID = navigationCursor ?? selectedItems.first
        let nextIndex: Int
        if let cursorID, let currentIndex = items.firstIndex(where: { $0.persistentModelID == cursorID }) {
            switch direction {
            case .up: nextIndex = max(0, currentIndex - 1)
            case .down: nextIndex = min(items.count - 1, currentIndex + 1)
            }
        } else {
            nextIndex = direction == .down ? 0 : items.count - 1
        }

        let targetID = items[nextIndex].persistentModelID
        navigationCursor = targetID
        if extendSelection {
            let anchor = selectionAnchor ?? cursorID ?? targetID
            selectionAnchor = anchor
            guard let anchorIdx = items.firstIndex(where: { $0.persistentModelID == anchor }) else { return }
            let range = min(anchorIdx, nextIndex)...max(anchorIdx, nextIndex)
            selectedItems = Set(items[range].map(\.persistentModelID))
        } else {
            selectedItems = [targetID]
            selectionAnchor = nil
        }
        scrollTarget = targetID
    }

    /// 主窗口没有面板可占，拆分页开在独立的小窗里；规则、预览、按键和快捷面板那页一样。
    private func beginSplit(_ item: ClipItem) {
        guard let source = ClipSplit.source(of: item) else { return }
        let isText = { if case .text = source { return true } else { return false } }()
        SplitWindowController.shared.show(
            source: source,
            onConfirm: { pieces in
                guard !item.isGone else { return }
                let result = ClipSplit.apply(pieces, replacing: item, in: modelContext)
                ClipItemStore.refreshAllStoresNow()
                guard let first = result.first else { return }
                let firstID = first.persistentModelID
                selectedItems = [firstID]
                navigationCursor = firstID
                scrollTarget = firstID
            },
            onRelay: isText ? { pieces in RelayManager.shared.addToQueue(texts: pieces) } : nil
        )
    }

    private func mergeSelectedItems() {
        guard let newItem = ClipMerge.merge(selectedClipItems, in: modelContext) else { return }
        ClipItemStore.refreshAllStoresNow()
        let newID = newItem.persistentModelID
        selectedItems = [newID]
        navigationCursor = newID
        scrollTarget = newID
    }

    private func openSelection(_ item: ClipItem) {
        guard let route = QuickLookHelper.shared.openRoute(for: item, reveal: previewReveal) else { return }
        switch route {
        case .link(let url): NSWorkspace.shared.open(url)
        case .finder(let path): NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "")
        case .quickLook: QuickLookHelper.shared.toggle(item: item, reveal: previewReveal)
        }
    }

    private func handleMainCommandAction(_ action: CommandAction, item: ClipItem?) {
        showCommandPalette = false
        guard let item = item ?? selectedClipItems.first, !item.isGone else { return }
        switch action {
        case .zoom:
            if QuickLookHelper.shared.allowsZoom(item, reveal: previewReveal) {
                zoomReveal = QuickLookHelper.shared.zoomReveal(for: item, from: previewReveal)
                searchFocused = false
                zooming = true
            }
        case .panelSettings:
            openSettings(category: .quickPanel)
        case .paste:
            copyToClipboard(item)
        case .pasteAndDestroy:
            // Main window has no target app to paste into, so fall back to
            // "copy to clipboard, then destroy history" — users can then paste
            // elsewhere and the sensitive entry is gone regardless.
            if !item.isPinned && !item.isFavorite,
               !isItemInPreservedGroup(item) {
                copyToClipboard(item)
                let context = modelContext
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    ClipUndoCoordinator.shared.scheduleUndoableDelete(items: [item], context: context)
                }
            }
        case .cmdEnter:
            // 和快捷面板一致：⌘↩ 只做纯文本，任何条目都不在这里开链接
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(item.content, forType: .string)
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
        case .copy:
            if selectedItems.count > 1 {
                copySelectedToClipboard()
            } else {
                copyToClipboard(item)
            }
        case .retryOCR:
            if item.contentType == .image, item.imageData != nil {
                OCRTaskCoordinator.shared.retry(itemID: item.itemID)
            }
        case .pasteOCR:
            // The main window has no target app to paste into — copy the OCR text
            // to the clipboard instead (mirrors how `.paste` behaves here).
            if let ocr = item.ocrText, !ocr.isEmpty {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.setString(ocr, forType: .string)
                ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
            } else {
                // Auto-OCR may be off / not run yet: recognize on demand, then copy.
                let id = item.itemID
                Task {
                    if let text = await OCRTaskCoordinator.shared.recognizeOnDemandWithProgress(itemID: id), !text.isEmpty {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        pasteboard.setString(text, forType: .string)
                        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
                    } else {
                        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("detail.ocr.empty"), icon: .info))
                    }
                }
            }
        case .openLink(let url, _, _):
            if let target = URL.fromLinkString(url) {
                NSWorkspace.shared.open(target)
            }
        case .pasteEntityCode(let code):
            // 主窗口里没有粘贴目标，和 copyColorFormat 一样落到剪贴板。
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(code, forType: .string)
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
        case .openInPreview:
            QuickLookHelper.shared.present(item: item, reveal: previewReveal)
        case .addToRelay:
            let items = selectedItems.count > 1 ? selectedClipItems : [item]
            RelayManager.shared.addToQueue(clipItems: items)
        case .split:
            beginSplit(item)
        case .pin:
            // Toggle lives here in the row; the action itself is a plain set/unset.
            let items = selectedItems.count > 1 ? selectedClipItems : [item]
            let shouldPin = !items.contains(where: \.isPinned)
            ActionExecutor.applyMetadata([shouldPin ? .pin : .unpin], to: items, context: modelContext)
        case .toggleSensitive:
            let items = selectedItems.count > 1 ? selectedClipItems : [item]
            let shouldMark = !items.contains(where: \.isSensitive)
            ActionExecutor.applyMetadata([shouldMark ? .markSensitive : .unmarkSensitive], to: items, context: modelContext)
        case .copyColorFormat(let format, _):
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(format, forType: .string)
            ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
        case .showInFinder:
            let path = item.revealableFinderPath ?? item.content.components(separatedBy: "\n")
                .first { !$0.isEmpty }.map { ($0 as NSString).expandingTildeInPath }
            if let path { NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: "") }
        case .edit:
            editor.begin(item)
        case .merge:
            mergeSelectedItems()
        case .delete:
            deleteSelectedItems()
        case .runRule(let ruleID, _):
            let descriptor = FetchDescriptor<AutomationRule>(
                predicate: #Predicate { $0.ruleID == ruleID }
            )
            if let rule = try? modelContext.fetch(descriptor).first {
                applyAutomationRule(rule, to: item)
            }
        }
    }

    /// ⌘K 和右上角的「更多」共用同一浮窗，不依赖某一条列表行是否仍可见。
    private func syncMainPalette() {
        let owner = CommandPalettePanel.mainWindow
        guard showCommandPalette else {
            owner.hide()
            return
        }
        let items = selectedClipItems
        guard let item = items.first, items.count == selectedItems.count,
              let window = WindowManager.shared.window(for: "main"), window.isVisible else {
            showCommandPalette = false
            owner.hide(animated: false)
            return
        }
        let rules = ProManager.AUTOMATION_ENABLED
            ? fetchEnabledAutomationRules().filter { $0.canRunManually(on: items) } : []
        let card = CommandPaletteContent(
            item: item, reveal: previewReveal, isMultiSelected: items.count > 1, selection: items,
            manualRules: Array(rules.prefix(5)),
            preservedGroupNames: SmartGroupRetention.preservedGroupNames(in: modelContext),
            onAction: { handleMainCommandAction($0, item: item) },
            onDismiss: { showCommandPalette = false },
            host: .main, opensDown: true, enlargedLabel: true
        )
        .modelContext(modelContext)
        .environment(\.studioAccent, accent)
        .tint(accent.color)
        owner.show(content: card, width: CommandPaletteContent.cardWidth, parent: window, fromToolbar: true,
                   shelfDock: nil, onDismiss: { showCommandPalette = false })
    }

    private func isItemInPreservedGroup(_ item: ClipItem) -> Bool {
        guard let group = item.groupName, !group.isEmpty else { return false }
        let preserved = SmartGroupRetention.preservedGroupNames(in: modelContext)
        return preserved.contains(group)
    }

    private func copySelectedToClipboard() {
        let items = selectedClipItems.sorted { $0.createdAt < $1.createdAt }
        guard !items.isEmpty else { return }
        clipboardManager.copySelection(items)
        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
    }

    private func copyToClipboard(_ item: ClipItem) {
        clipboardManager.writeToPasteboard(item)
        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
    }

    private func fetchEnabledAutomationRules() -> [AutomationRule] {
        let descriptor = FetchDescriptor<AutomationRule>(
            predicate: #Predicate { $0.enabled },
            sortBy: [SortDescriptor(\.sortOrder)]
        )
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    /// Rule applies to the whole selection when `item` is part of a multi-select.
    private func applyAutomationRule(_ rule: AutomationRule, to item: ClipItem) {
        let items: [ClipItem]
        if selectedItems.contains(item.persistentModelID), selectedItems.count > 1 {
            items = selectedClipItems
        } else {
            items = [item]
        }
        ActionExecutor.apply(rule, to: items, host: PlainActionHost(source: .mainWindow), context: modelContext)
    }

    private func changeGroupIcon(name: String) {
        let descriptor = FetchDescriptor<SmartGroup>(predicate: #Predicate { $0.name == name })
        guard let group = try? modelContext.fetch(descriptor).first else { return }
        guard let result = GroupEditorPanel.show(name: group.name, icon: group.icon, preservesItems: group.preservesItems) else { return }
        group.icon = result.icon
        group.preservesItems = result.preservesItems
        ClipItemStore.saveAndNotify(modelContext)
    }

    private func editGroup(name: String) {
        let descriptor = FetchDescriptor<SmartGroup>(predicate: #Predicate { $0.name == name })
        guard let group = try? modelContext.fetch(descriptor).first else { return }
        let oldName = group.name
        AppMenuActions.showEditGroupAlert(group: group, context: modelContext)
        // Update ClipItem.groupName if name changed
        if group.name != oldName {
            let itemDescriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { $0.groupName == oldName })
            if let items = try? modelContext.fetch(itemDescriptor) {
                for item in items { item.groupName = group.name }
            }
            ClipItemStore.saveAndNotify(modelContext)
            if selectedFilter == .group(oldName) {
                selectedFilter = .group(group.name)
            }
        }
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
        guard let result = GroupEditorPanel.show() else { return }
        // Ensure group exists (upsert)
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

    /// Right-click "Clear items under this filter" handler. Honors the same
    /// safety rules as global Clear All: skips pinned items and items in groups
    /// flagged as `preservesItems`.
    private func clearItems(inScope scope: SidebarFilter) {
        let preserved = SmartGroupRetention.preservedGroupNames(in: modelContext)
        let descriptor: FetchDescriptor<ClipItem>
        switch scope {
        case .type(let type):
            let raw = type.rawValue
            descriptor = FetchDescriptor<ClipItem>(
                predicate: #Predicate { !$0.isPinned && $0.contentTypeRaw == raw }
            )
        case .group(let name):
            descriptor = FetchDescriptor<ClipItem>(
                predicate: #Predicate { !$0.isPinned && $0.groupName == name }
            )
        case .app(let appName):
            if appName.isEmpty {
                descriptor = FetchDescriptor<ClipItem>(
                    predicate: #Predicate { !$0.isPinned && $0.sourceApp == nil }
                )
            } else {
                descriptor = FetchDescriptor<ClipItem>(
                    predicate: #Predicate { !$0.isPinned && $0.sourceApp == appName }
                )
            }
        case .all, .pinned, .sensitive, .aiAgent, .sms:
            return
        }

        guard let fetched = try? modelContext.fetch(descriptor) else { return }
        let deletable = SmartGroupRetention.filterDeletableItems(fetched, preservedGroupNames: preserved)
        guard !deletable.isEmpty else {
            let info = NSAlert()
            info.messageText = L10n.tr("action.clearScope.empty")
            info.alertStyle = .informational
            info.addButton(withTitle: L10n.tr("action.confirm"))
            info.runModal()
            return
        }

        let alert = NSAlert()
        alert.messageText = L10n.tr("action.clearScope.title", scope.title)
        alert.informativeText = L10n.tr("action.clearScope.confirm", deletable.count)
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.tr("action.delete"))
        alert.addButton(withTitle: L10n.tr("action.cancel"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        if selectedFilter == scope {
            selectedFilter = .all
        }
        runBulkClear(title: L10n.tr("action.clearScope.title", scope.title), items: deletable)
    }

    /// Show a non-blocking progress sheet (when the set is large enough to feel
    /// laggy) and dispatch deletion through the batched async path. Smaller sets
    /// fall through to the synchronous path so the sheet doesn't flash.
    private func runBulkClear(title: String, items: [ClipItem]) {
        guard !items.isEmpty else { return }
        let total = items.count
        if total < Self.bulkClearProgressThreshold {
            ClipItemStore.deleteAndNotify(items, from: modelContext)
            return
        }
        clearTitle = title
        clearProgress = 0
        clearProgressText = "0 / \(total)"
        isClearing = true
        Task { @MainActor in
            await ClipItemStore.deleteAndNotifyBatched(items, from: modelContext) { done, total in
                clearProgress = Double(done) / Double(max(total, 1))
                clearProgressText = "\(done) / \(total)"
            }
            isClearing = false
        }
    }

    private static let bulkClearProgressThreshold = 200

    private func deleteSelectedItems() {
        let items = visualOrderedItems
        let visibleIDs = Set(items.map(\.persistentModelID))
        let idsToDelete = selectedItems.intersection(visibleIDs)
        guard !idsToDelete.isEmpty else { return }

        // Find the lowest index among deleted items for successor selection
        let firstDeletedIdx = items.firstIndex { idsToDelete.contains($0.persistentModelID) }

        let itemsToDelete = items.filter { idsToDelete.contains($0.persistentModelID) }
        ClipUndoCoordinator.shared.scheduleUndoableDelete(items: itemsToDelete, context: modelContext)

        // Select next item after deletion
        let remaining = items.filter { !idsToDelete.contains($0.persistentModelID) }
        if !remaining.isEmpty, let idx = firstDeletedIdx {
            let nextIdx = min(idx, remaining.count - 1)
            let nextID = remaining[nextIdx].persistentModelID
            selectedItems = [nextID]
            navigationCursor = nextID
            selectionAnchor = nextID
            scrollTarget = nextID
        } else {
            selectedItems.removeAll()
            navigationCursor = nil
            selectionAnchor = nil
        }
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailView: some View {
        if selectedItems.count == 1, let item = selectedItem {
            ClipDetailView(item: item, reveal: previewReveal, clipboardManager: clipboardManager,
                           showCommandPalette: $showCommandPalette, editor: editor,
                           onCommand: { handleMainCommandAction($0, item: item) }, searchText: searchText)
                .environment(\.studioGroups, StudioGroups(store: store, assign: assignToGroup,
                                                          remove: removeFromGroup, create: showNewGroupAlert))
        } else if selectedItems.count > 1 {
            multiSelectView
        } else {
            VStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(accent.color.gradient)
                        .frame(width: 70, height: 68)
                        .rotationEffect(.degrees(-8))
                    VStack(alignment: .leading, spacing: 6) {
                        Capsule().fill(accent.color).frame(width: 18, height: 4)
                        ForEach([36, 30, 34, 23], id: \.self) { width in
                            Capsule().fill(Color.black.opacity(0.16)).frame(width: CGFloat(width), height: 3)
                        }
                    }
                    .frame(width: 58, height: 74)
                    .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    .shadow(color: .black.opacity(0.13), radius: 5, y: 2)
                    .rotationEffect(.degrees(11)).offset(x: 24)
                    SettingsArtwork.vista.image.scaledToFill()
                        .frame(width: 63, height: 46)
                        .clipShape(RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.white, lineWidth: 3))
                        .shadow(color: .black.opacity(0.15), radius: 5, y: 3)
                        .rotationEffect(.degrees(-10)).offset(x: -23, y: 9)
                }
                .frame(height: 104)
                .accessibilityHidden(true)
                Text(L10n.tr("detail.select"))
                    .font(.system(size: 16, weight: .semibold))
                Text(L10n.tr("detail.selectHint"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 18)
            .padding(.bottom, 61)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Multi-Select View

    private var selectedClipItems: [ClipItem] {
        let ids = selectedItems
        return filteredItems.filter { ids.contains($0.persistentModelID) }
    }

    @ViewBuilder
    private var multiSelectView: some View {
        let items = selectedClipItems
        let hasPinned = items.contains(where: \.isPinned)
        let hasSensitive = items.contains(where: \.isSensitive)
        let hasGrouped = items.contains(where: { $0.groupName != nil })
        let allMergeable = ClipMerge.canMerge(items)

        VStack(spacing: 0) {
            Spacer()

            Text(L10n.tr("detail.multiSelected", selectedItems.count))
                .font(.system(size: 22, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary.opacity(0.6))
                .padding(.bottom, 12)

            // Type summary chips
            multiSelectTypeChips(items)
                .padding(.bottom, 24)

            // Action list
            VStack(spacing: 0) {
                multiActionRow(L10n.tr("action.mergeCopy"), icon: "doc.on.doc") {
                    copySelectedToClipboard()
                }
                multiActionRow(hasPinned ? L10n.tr("action.unpin") : L10n.tr("action.pin"), icon: hasPinned ? "pin.slash" : "pin") {
                    ActionExecutor.applyMetadata([hasPinned ? .unpin : .pin], to: items, context: modelContext)
                }
                multiActionRow(hasSensitive ? L10n.tr("sensitive.unmarkSensitive") : L10n.tr("sensitive.markSensitive"), icon: hasSensitive ? "lock.open" : "lock.shield") {
                    ActionExecutor.applyMetadata([hasSensitive ? .unmarkSensitive : .markSensitive], to: items, context: modelContext)
                }
                if allMergeable {
                    multiActionRow(L10n.tr("action.merge"), icon: "arrow.triangle.merge") {
                        mergeSelectedItems()
                    }
                }
                multiActionGroupMenu(items: items)
                if hasGrouped {
                    multiActionRow(L10n.tr("action.removeFromGroup"), icon: "folder.badge.minus") {
                        removeFromGroup(items: items)
                    }
                }
                multiActionRow(L10n.tr("relay.addToQueue"), icon: "arrow.right.arrow.left") {
                    RelayManager.shared.addToQueue(clipItems: items)
                }

                // Separator before delete
                Divider().padding(.vertical, 4)

                Button {
                    deleteSelectedItems()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "trash")
                            .font(.system(size: 12))
                            .frame(width: 18)
                        Text(L10n.tr("action.deleteSelected", selectedItems.count))
                            .font(.system(size: 12))
                        Spacer()
                    }
                    .foregroundStyle(.red)
                    .padding(.vertical, 6)
                    .padding(.horizontal, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(maxWidth: 200)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func multiActionRow(_ title: String, icon: String, trailing: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12))
                Spacer()
                if let trailing {
                    Image(systemName: trailing)
                        .font(.system(size: 9))
                        .foregroundStyle(.quaternary)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func multiActionGroupMenu(items: [ClipItem]) -> some View {
        Menu {
            ForEach(store.sidebarCounts.byGroup, id: \.name) { group in
                Button(group.name) { assignToGroup(items: items, name: group.name) }
            }
            if !store.sidebarCounts.byGroup.isEmpty { Divider() }
            Button(L10n.tr("action.newGroup")) { showNewGroupAlert(for: items) }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder.badge.plus")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)
                Text(L10n.tr("action.assignGroup"))
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9))
                    .foregroundStyle(.quaternary)
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
    }

    @ViewBuilder
    private func multiSelectTypeChips(_ items: [ClipItem]) -> some View {
        let counts = items.reduce(into: [ClipContentType: Int]()) { $0[$1.contentType, default: 0] += 1 }
        let sorted = counts.sorted { $0.value > $1.value }

        WrappingHStack(spacing: 6, lineSpacing: 6) {
            ForEach(sorted, id: \.key) { type, count in
                HStack(spacing: 4) {
                    Image(systemName: type.icon)
                        .font(.system(size: 10))
                    Text(type.label)
                        .font(.system(size: 11, weight: .medium))
                    Text("\(count)")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .fixedSize()
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
    }

    private func multiSelectCard(item: ClipItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: item.contentType.icon)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text(item.contentType.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }

            if item.contentType == .image, let data = item.imageData, let img = NSImage(data: data) {
                Image(nsImage: img)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 95)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Text(cardTitle(for: item))
                    .font(.system(size: 12))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(width: 200, height: 150)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func cardColor(for item: ClipItem) -> Color {
        switch item.contentType {
        case .text: return .blue
        case .link: return .purple
        case .image: return .green
        case .file: return .orange
        case .video: return .pink
        case .audio: return .cyan
        default: return .gray
        }
    }

    private func cardTitle(for item: ClipItem) -> String {
        switch item.contentType {
        case .link: return item.linkTitle ?? item.content
        case .file, .video, .audio, .document, .archive, .application:
            return URL(fileURLWithPath: item.content.components(separatedBy: "\n").first ?? "").lastPathComponent
        default:
            return item.content.components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }.joined(separator: " ")
        }
    }
}

// MARK: - List Row

struct ClipItemListRow: View {
    let item: ClipItem
    var isSelected: Bool = false
    var groupIcon: String?
    var searchText: String = ""

    var body: some View {
        ClipRow(item: item, isSelected: isSelected, titleWeight: .regular, groupIcon: groupIcon, searchText: searchText)
            .padding(.vertical, 2)
            .transaction { $0.animation = nil }
    }
}

@MainActor
func formatTimeAgo(_ date: Date) -> String {
    let interval = Date().timeIntervalSince(date)
    switch interval {
    case ..<60: return L10n.tr("time.now")
    case ..<3600: return L10n.tr("time.minutes", Int(interval / 60))
    case ..<86400: return L10n.tr("time.hours", Int(interval / 3600))
    case ..<604_800: return L10n.tr("time.days", Int(interval / 86400))
    case ..<2_592_000: return L10n.tr("time.weeks", Int(interval / 604_800))
    case ..<31_536_000: return L10n.tr("time.months", Int(interval / 2_592_000))
    default: return L10n.tr("time.years", Int(interval / 31_536_000))
    }
}

struct TypeDropDelegate: DropDelegate {
    let target: ClipContentType
    @Binding var dragging: ClipContentType?
    @Binding var types: [ClipContentType]

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        ClipContentType.saveTypeOrder(types)
        NotificationCenter.default.post(name: .typeOrderDidChange, object: nil)
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let source = dragging, source != target,
              let fromIdx = types.firstIndex(of: source),
              let toIdx = types.firstIndex(of: target)
        else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            types.move(fromOffsets: IndexSet(integer: fromIdx), toOffset: toIdx > fromIdx ? toIdx + 1 : toIdx)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func validateDrop(info: DropInfo) -> Bool {
        dragging != nil
    }
}

struct GroupDropDelegate: DropDelegate {
    let target: String
    @Binding var dragging: String?
    let store: ClipItemStore
    let modelContext: ModelContext

    func performDrop(info: DropInfo) -> Bool {
        guard dragging != nil else { return false }
        dragging = nil
        // Persist new sort order to SmartGroup table
        let descriptor = FetchDescriptor<SmartGroup>(sortBy: [SortDescriptor(\.sortOrder)])
        guard let groups = try? modelContext.fetch(descriptor) else { return true }
        let currentOrder = store.sidebarCounts.byGroup.map(\.name)
        for (idx, name) in currentOrder.enumerated() {
            groups.first { $0.name == name }?.sortOrder = idx
        }
        ClipItemStore.saveAndNotify(modelContext)
        return true
    }

    func dropEntered(info: DropInfo) {
        guard let source = dragging, source != target else { return }
        var groups = store.sidebarCounts.byGroup
        guard let fromIdx = groups.firstIndex(where: { $0.name == source }),
              let toIdx = groups.firstIndex(where: { $0.name == target })
        else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            groups.move(fromOffsets: IndexSet(integer: fromIdx), toOffset: toIdx > fromIdx ? toIdx + 1 : toIdx)
            store.sidebarCounts.byGroup = groups
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func validateDrop(info: DropInfo) -> Bool {
        dragging != nil
    }
}

// MARK: - WrappingHStack

/// Flow layout that wraps children onto additional lines when they don't fit
/// on one row. Used by the multi-select type chips so 10+ types don't get
/// squeezed into vertical single-glyph columns.
struct WrappingHStack: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6
    var alignment: HorizontalAlignment = .center

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        return computeLayout(maxWidth: maxWidth, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = computeLayout(maxWidth: bounds.width, subviews: subviews)
        for (idx, frame) in result.frames.enumerated() {
            subviews[idx].place(
                at: CGPoint(x: bounds.minX + frame.origin.x, y: bounds.minY + frame.origin.y),
                proposal: ProposedViewSize(width: frame.size.width, height: frame.size.height)
            )
        }
    }

    private func computeLayout(maxWidth: CGFloat, subviews: Subviews) -> (size: CGSize, frames: [CGRect]) {
        var rows: [[(index: Int, size: CGSize)]] = [[]]
        var rowWidth: CGFloat = 0
        var totalHeight: CGFloat = 0
        var rowHeight: CGFloat = 0
        var contentWidth: CGFloat = 0

        for (idx, sub) in subviews.enumerated() {
            let size = sub.sizeThatFits(.unspecified)
            let needsNewRow = !rows.last!.isEmpty && rowWidth + spacing + size.width > maxWidth
            if needsNewRow {
                totalHeight += rowHeight + lineSpacing
                rows.append([])
                rowWidth = 0
                rowHeight = 0
            }
            rows[rows.count - 1].append((idx, size))
            rowWidth += (rows.last!.count == 1 ? 0 : spacing) + size.width
            rowHeight = max(rowHeight, size.height)
            contentWidth = max(contentWidth, rowWidth)
        }
        totalHeight += rowHeight

        var frames = Array(repeating: CGRect.zero, count: subviews.count)
        var y: CGFloat = 0
        for row in rows {
            let rowTotalWidth = row.reduce(CGFloat(0)) { $0 + $1.size.width } + spacing * CGFloat(max(row.count - 1, 0))
            let rowRowHeight = row.map(\.size.height).max() ?? 0
            var x: CGFloat
            switch alignment {
            case .leading:
                x = 0
            case .trailing:
                x = max(0, maxWidth - rowTotalWidth)
            default:
                x = max(0, (maxWidth - rowTotalWidth) / 2)
            }
            for entry in row {
                frames[entry.index] = CGRect(
                    x: x,
                    y: y + (rowRowHeight - entry.size.height) / 2,
                    width: entry.size.width,
                    height: entry.size.height
                )
                x += entry.size.width + spacing
            }
            y += rowRowHeight + lineSpacing
        }
        return (CGSize(width: contentWidth, height: totalHeight), frames)
    }
}

/// SwiftUI's idealWidth is only a hint. Apply saved widths after the split
/// has its columns, before observing divider moves. Keep the same history
/// preference when the sidebar is hidden.
struct MainSplitSizing: NSViewRepresentable {
    var defaults: UserDefaults = .standard
    var showsSidebar = true

    final class Anchor: NSView {
        private static let key = "MainManagerWindow.columnWidths"
        private weak var split: NSSplitView?
        var defaults: UserDefaults = .standard
        var showsSidebar: Bool? {
            didSet {
                guard showsSidebar != oldValue else { return }
                detach()
                DispatchQueue.main.async { [weak self] in self?.attach() }
            }
        }

        func detach() {
            split = nil
        }

        private var widths: [String: CGFloat] {
            defaults.dictionary(forKey: Self.key) as? [String: CGFloat] ?? [:]
        }

        private func attach() {
            var parent = superview
            while let view = parent, !(view is NSSplitView) { parent = view.superview }
            guard let splitView = parent as? NSSplitView, split == nil,
                  let showsSidebar, splitView.arrangedSubviews.count == (showsSidebar ? 3 : 2) else { return }
            let saved = widths
            let history = saved["history"] ?? 318
            if showsSidebar {
                splitView.setPosition(saved["sidebar"] ?? 191, ofDividerAt: 0)
                let sidebar = (splitView.delegate as? NSSplitViewController)?.splitViewItems.first
                let priority = sidebar?.holdingPriority
                sidebar?.holdingPriority = .init(999)
                let origin = splitView.arrangedSubviews[0].frame.width + splitView.dividerThickness
                splitView.setPosition(origin + history, ofDividerAt: 1)
                if let priority { sidebar?.holdingPriority = priority }
            } else {
                splitView.setPosition(history, ofDividerAt: 0)
            }
            split = splitView
            (splitView.window as? CallbackWindow)?.beginDividerDrag = { [weak self] point in
                self?.beginDrag(at: point)
            }
        }

        // Resize notifications also fire for tiling and programmatic setPosition.
        // Only commit the column at the actual divider, never its constrained neighbours.
        private func beginDrag(at point: NSPoint) -> (() -> Void)? {
            guard let split, let parent = split.superview, let showsSidebar,
                  split.arrangedSubviews.count == (showsSidebar ? 3 : 2),
                  split.hitTest(parent.convert(point, from: nil)) === split else { return nil }
            let x = split.convert(point, from: nil).x
            let columns = split.arrangedSubviews.dropLast()
            guard let index = columns.indices.min(by: {
                abs(columns[$0].frame.maxX - x) < abs(columns[$1].frame.maxX - x)
            }) else { return nil }
            let column = columns[index]
            let start = column.frame.width
            let total = split.bounds.width
            return { [weak self, weak split, weak column] in
                guard let self, let split, split === self.split, let column,
                      split.bounds.width == total, column.frame.width != start else { return }
                var saved = self.widths
                saved[showsSidebar && index == 0 ? "sidebar" : "history"] = column.frame.width
                self.defaults.set(saved, forKey: Self.key)
            }
        }
    }

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.defaults = defaults
        view.showsSidebar = showsSidebar
    }

    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.detach() }
}
