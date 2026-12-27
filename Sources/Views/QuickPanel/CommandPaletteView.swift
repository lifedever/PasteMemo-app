import SwiftUI

@MainActor
enum CommandAction: Hashable {
    case paste
    case zoom, pick, panelSettings
    /// Paste the item, then delete it from history with an 8s undo window.
    /// Intended for one-shot values (OTP codes, temporary tokens) that should
    /// leave no trace after use. Suppressed for pinned / favourited items and
    /// for clips in a group flagged `preservesItems`.
    case pasteAndDestroy
    /// ⌘↩ 的镜像：纯文本粘贴 / 粘贴路径，永远不开链接。`hasKey` 为 false 时让出
    /// 字母键 `P`——那一行有链接可开时 `P` 归 `openLink`，⌘↩ 和底栏提示不受影响。
    case cmdEnter(label: String, hasKey: Bool)
    case copyColorFormat(format: String, label: String)
    /// 打开链接。条目本身就是链接时 `display` 为 nil（标签用通用的「打开链接」），
    /// 混合文本里解析出来的片段则带上 host。⌘↩ 一律是纯文本粘贴，开链接只走这里
    /// 和 ⌘O——两种条目在这件事上没有区别。
    /// `primary` 标记拿 `P` 的那行：多个链接时后面几行挂同一个键，徽章会显示一个
    /// 永远按不到的字母。
    case openLink(url: String, display: String?, primary: Bool)
    /// Paste an access / verification code found inside a mixed-text clip.
    case pasteEntityCode(code: String)
    case retryOCR
    /// Paste the item's recognized OCR text into the frontmost app (runs OCR on
    /// demand first when the text isn't cached). Falls back to clipboard when
    /// there's no target app, e.g. in the main window.
    case pasteOCR
    /// 查看条目内容。`usesPreviewApp` 为真时交给 Preview.app（图片 / PDF），否则走
    /// Quick Look。分两条路是因为 Preview.app 打不开纯文本，而 Quick Look 什么都能显示
    /// ——统一走 Preview.app 的话，文本条目点下去 Preview 只会被拉到前台、不开窗。
    case openInPreview(usesPreviewApp: Bool)
    case showInFinder
    case copy
    case addToRelay
    /// Opens the split page (quick panel) / split window (main window) — see `ClipSplit`.
    case split
    case pin(isPinned: Bool)
    case toggleSensitive(isSensitive: Bool)
    /// 改写条目文字（只有快捷面板会放出这一行，见 `CommandPaletteContent.canEdit`）。
    /// `E` 和面板里的 ⌘E 对上——卡片匹配字母不看修饰键，菜单开着时按 ⌘E 也落到这一行。
    case edit
    /// Multi-select only: replace the selection with one clip — see `ClipMerge`.
    case merge
    case delete
    /// Trigger a manual-trigger automation rule. Carries the rule's ID so the
    /// host can refetch and execute without keeping a SwiftData reference in
    /// a Hashable enum.
    case runRule(ruleID: String, displayName: String)

    var icon: String {
        switch self {
        case .zoom: "eye"
        case .pick: "checklist"
        case .panelSettings: "slider.horizontal.3"
        case .paste: "doc.on.clipboard"
        case .pasteAndDestroy: "flame"
        case .cmdEnter: "textformat"
        case .copyColorFormat: "paintpalette"
        case .openLink: "link"
        case .pasteEntityCode: "key"
        case .retryOCR: "text.viewfinder"
        case .pasteOCR: "doc.text"
        case .openInPreview(let usesPreviewApp): usesPreviewApp ? "photo.on.rectangle.angled" : "eye"
        case .showInFinder: "folder"
        case .copy: "doc.on.doc"
        case .addToRelay: "arrow.right.arrow.left"
        case .split: "scissors"
        case .pin(let pinned): pinned ? "pin.slash" : "pin"
        case .toggleSensitive(let sensitive): sensitive ? "lock.open" : "lock.shield"
        case .edit: "pencil"
        case .merge: "arrow.triangle.merge"
        case .delete: "trash"
        case .runRule: "sparkles"
        }
    }

    var label: String {
        switch self {
        case .zoom: L10n.tr("quick.preview")
        case .pick: L10n.tr("studio.select")
        case .panelSettings: L10n.tr("settings.quickPanel")
        case .paste: L10n.tr("cmd.paste")
        case .pasteAndDestroy: L10n.tr("cmd.pasteAndDestroy")
        case .cmdEnter(let label, _): label
        case .copyColorFormat(_, let label): label
        case .openLink(_, let display, _):
            display.map { L10n.tr("cmd.openEntity", $0) } ?? L10n.tr("cmd.openLink")
        case .pasteEntityCode(let code): L10n.tr("cmd.pasteEntity", code)
        case .retryOCR: L10n.tr("cmd.retryOCR")
        case .pasteOCR: L10n.tr("cmd.pasteOCR")
        case .openInPreview(let usesPreviewApp):
            usesPreviewApp ? L10n.tr("cmd.openInPreview") : L10n.tr("cmd.quickLook")
        case .showInFinder: L10n.tr("cmd.showInFinder")
        case .copy: L10n.tr("cmd.copy")
        case .addToRelay: L10n.tr("relay.addToQueue")
        case .split: L10n.tr("action.split")
        case .pin(let pinned): pinned ? L10n.tr("action.unpin") : L10n.tr("action.pin")
        case .toggleSensitive(let sensitive): sensitive ? L10n.tr("sensitive.unmarkSensitive") : L10n.tr("sensitive.markSensitive")
        case .edit: L10n.tr("action.edit")
        case .merge: L10n.tr("action.merge")
        case .delete: L10n.tr("storage.deleteRecords")
        case .runRule(_, let displayName): displayName
        }
    }

    var shortcutKey: String? {
        switch self {
        case .zoom, .pick, .panelSettings: nil
        case .paste: "V"
        case .pasteAndDestroy: "B"
        case .cmdEnter(_, let hasKey): hasKey ? "P" : nil
        case .copyColorFormat: "P"
        case .openLink(_, _, let primary): primary ? "P" : nil
        case .pasteEntityCode: "K"
        case .retryOCR: "Y"
        case .pasteOCR: "G"
        case .openInPreview: "L"
        case .showInFinder: "O"
        case .copy: "C"
        case .addToRelay: "R"
        case .split: "S"
        case .pin: "T"
        case .toggleSensitive: "H" // hide；`E` 让给了编辑
        case .edit: "E"
        case .merge: "M"
        case .delete: "D"
        case .runRule: nil
        }
    }

    var keyCode: Int? {
        switch self {
        case .zoom, .pick, .panelSettings: nil
        case .paste: 9       // V
        case .pasteAndDestroy: 11 // B
        case .cmdEnter(_, let hasKey): hasKey ? 35 : nil // P
        case .copyColorFormat: 35 // P
        case .openLink(_, _, let primary): primary ? 35 : nil // P
        case .pasteEntityCode: 40 // K
        case .retryOCR: 16   // Y
        case .pasteOCR: 5     // G
        case .openInPreview: 37 // L
        case .showInFinder: 31 // O
        case .copy: 8        // C
        case .addToRelay: 15 // R
        case .split: 1 // S
        case .pin: 17        // T
        case .toggleSensitive: 4  // H
        case .edit: 14       // E
        case .merge: 46      // M
        case .delete: 2      // D
        case .runRule: nil
        }
    }

    var isDestructive: Bool {
        switch self {
        case .delete, .pasteAndDestroy: true
        default: false
        }
    }

    /// Logical section for visually grouping the palette. A divider is drawn
    /// wherever two consecutive visible rows belong to different groups.
    /// 0 粘贴 · 1 识别与查看 · 2 复制与接力 · 3 管理 · 4 自动化
    var group: Int {
        switch self {
        case .paste, .pasteAndDestroy, .cmdEnter, .copyColorFormat: 0
        case .openLink, .pasteEntityCode,
             .retryOCR, .pasteOCR, .openInPreview, .showInFinder: 1
        case .copy, .addToRelay: 2
        case .edit, .split, .pin, .toggleSensitive, .merge, .delete, .pick, .zoom, .panelSettings: 3
        case .runRule: 4
        }
    }

    /// Actions whose handler tears down the whole Quick Panel. `handleCommandAction`
    /// skips the up-front `showCommandPalette = false` for these — otherwise the
    /// queued popover dismiss gets force-flushed by the panel's own `dismiss()`
    /// and the close stalls for a beat (the lag vs. a direct Enter paste).
    var dismissesQuickPanel: Bool {
        switch self {
        case .paste, .pasteAndDestroy, .cmdEnter, .copy, .pasteOCR, .showInFinder,
             .openLink, .pasteEntityCode: true
        default: false
        }
    }
}

/// macOS 26 上把 popover 的系统默认背景换成更通透的玻璃材质（与快捷面板本体的
/// Liquid Glass 呼应）；presentationBackground 的替换内容由 NSPopover 按自身外形
/// （含指向箭头）裁剪，不会破坏气泡形状。旧系统保持系统默认材质。
/// 注：完整 glassEffect 需要自定义形状、盖不住系统画的指向箭头，popover 形态下
/// ultraThinMaterial 是能做到的最大通透度。
/// popover 形态才需要固定宽度和 presentationBackground。嵌入玻璃浮层时两样都要
/// 去掉：presentationBackground 脱离 popover 上下文根本不生效（面板会没有底），
/// 而内层再钉一个 200pt 宽度会让外层容器和内容宽度对不上、两边空一圈。
private struct PaletteChrome: ViewModifier {
    let embedded: Bool

    func body(content: Content) -> some View {
        if embedded {
            content
        } else {
            content
                // 行内尺寸整体放大后 200 装不下「图标 + 文字 + 快捷键徽章」
                .frame(width: 272)
                .modifier(PaletteGlassBackground())
        }
    }
}

private struct PaletteGlassBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.presentationBackground(.ultraThinMaterial)
        } else {
            content
        }
    }
}

// MARK: - Command Palette Content (popover body)

struct CommandPaletteContent: View {
    let item: ClipItem?
    var reveal: PreviewReveal?
    let isMultiSelected: Bool
    /// The selected clips when several are. Non-empty switches the palette to the actions
    /// that act on all of them (`multiSelectionActions`); the main window doesn't pass it.
    var selection: [ClipItem] = []
    /// Manual-trigger rules shown inline in the palette. Capped to 5 at the
    /// call site so a big rule list doesn't drown out built-in actions.
    var manualRules: [AutomationRule] = []
    /// Group names flagged `preservesItems` at the moment the palette opened.
    /// Used to suppress `pasteAndDestroy` for items whose group forbids deletion.
    var preservedGroupNames: Set<String> = []
    /// 放出「编辑」一行。只有快捷面板传 true——主窗口详情区自带编辑按钮。
    var canEdit: Bool = false
    /// 放出「拆分」一行。快捷面板置顶时传 false：面板拿不到键盘，拆分页没法操作。
    var canSplit: Bool = true
    let onAction: (CommandAction) -> Void
    let onDismiss: () -> Void
    /// true：不自带宽度和背景，交给外部容器（快捷面板右下角的玻璃浮层）。
    /// false：保持 popover 形态需要的固定宽度 + presentationBackground——主窗口
    /// 仍走 popover，那条路径不能动。
    var embedded: Bool = false
    var toolbar = false
    var opensDown = false
    var showsPreviewKey = true
    var enlargedLabel = false
    @Environment(\.studioAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @State private var entered = false
    @State private var departing = false

    @State private var selectedIndex = 0
    @State private var filtering = false
    @State private var query = ""
    @FocusState private var filterFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The latest selection change came from the mouse: the list must not scroll under it
    /// (it used to centre the hovered row, which slid another row under the pointer, which
    /// took the selection, which scrolled again — rows mid-list were nearly unclickable).
    @State private var selectionFromHover = false
    /// Where the pointer was when the keyboard last moved the selection. A row that scrolls
    /// under a still pointer reports a hover too; only a pointer that moved means "this one".
    @State private var pointerAtKeyboardMove: CGPoint?
    @State private var keyMonitor: Any?
    @State private var flagsMonitor: Any?
    @State private var isOptionPressed = false
    /// 内容里认出来的链接 / 提取码。算一次存下来，不放进 `actions` 现算——键盘上下
    /// 移动焦点会反复求值 body，每次重跑一遍关键词扫描是白扔的开销。
    @State private var entities: [TextEntityExtractor.Entity] = []

    // keyCodes for digits 1..5 on an ANSI keyboard
    private static let digitKeyCodes: [Int] = [18, 19, 20, 21, 23]

    /// True when the current single-selection item can be paste-and-destroyed.
    /// Intentionally gated on single selection: multi-select paste-and-destroy is
    /// ambiguous (delete every selected item? only the active one?) so we skip it
    /// in that mode. Also suppressed for pinned / favourited items and for items
    /// whose group opts out of deletion via `SmartGroup.preservesItems`.
    private var canPasteAndDestroy: Bool {
        guard !isMultiSelected, let item else { return false }
        if item.isPinned || item.isFavorite { return false }
        if let group = item.groupName, !group.isEmpty, preservedGroupNames.contains(group) {
            return false
        }
        return true
    }

    /// ⌘K 里 `P` 该开的链接。判定和执行都由 `TextEntityExtractor.openableLink`
    /// 给，快捷面板的键监听走同一个函数，不会和这里说的不一样。
    private var openableLink: (url: String, display: String?)? {
        guard !isMultiSelected, let item else { return nil }
        return TextEntityExtractor.openableLink(for: item)
    }

    /// Only what acts on every selected clip; anything about one clip (open link, OCR,
    /// preview, split…) is left out. Rules come in pre-filtered from the call site.
    private var multiSelectionActions: [CommandAction] {
        var list: [CommandAction] = [
            .paste,
            .cmdEnter(label: L10n.tr("cmd.pasteAsPlainText"), hasKey: true),
            .copy,
            .addToRelay,
            .pin(isPinned: selection.contains(where: \.isPinned)),
            .toggleSensitive(isSensitive: selection.contains(where: \.isSensitive)),
        ]
        if ClipMerge.canMerge(selection) {
            list.append(.merge)
        }
        list.append(.delete)
        for rule in manualRules {
            list.append(.runRule(ruleID: rule.ruleID, displayName: rule.isBuiltIn ? L10n.tr(rule.name) : rule.name))
        }
        return list
    }

    var actions: [CommandAction] {
        guard item?.isGone != true else { return [] }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var ordered = availableActions
        if !isMultiSelected, let item {
            var first: [CommandAction] = [.paste, .copy]
            if QuickLookHelper.shared.allowsPreview(item, reveal: reveal) { first.append(.zoom) }
            first += [.pin(isPinned: item.isPinned), .addToRelay, .pick, .delete]
            ordered = first + ordered.filter { !first.contains($0) }
        }
        if toolbar { ordered.insert(.panelSettings, at: 0) }
        return term.isEmpty ? ordered : ordered.filter { displayLabel(for: $0).localizedCaseInsensitiveContains(term) }
    }

    private var availableActions: [CommandAction] {
        if selection.count > 1 { return multiSelectionActions }
        var list: [CommandAction] = [.paste]
        if canPasteAndDestroy {
            list.append(.pasteAndDestroy)
        }
        if let item, item.contentType == .color, let parsed = ColorConverter.parse(item.content) {
            let alt = parsed.alternateFormat
            let altValue = parsed.formatted(alt)
            list.append(.copyColorFormat(
                format: altValue,
                label: L10n.tr("cmd.copyAs", alt.rawValue)
            ))
        } else if let item, item.contentType != .color {
            // 有链接可开时让出 `P`（见下面的 openLink），⌘↩ 和底栏提示照常
            list.append(.cmdEnter(
                label: cmdEnterLabel(for: item),
                hasKey: openableLink == nil
            ))
        }
        // 打开链接：条目整条是链接、或者内容里解析出了链接，都走这一行，`P` 键。
        // ⌘↩ 不参与——它是纯文本粘贴，见上面的 cmdEnter。
        if let openableLink {
            list.append(.openLink(
                url: openableLink.url, display: openableLink.display, primary: true
            ))
        }
        // 多出来的片段链接不给字母键，方向键可达
        for link in entities.filter({ $0.kind == .link }).dropFirst() {
            list.append(.openLink(url: link.value, display: link.display, primary: false))
        }
        if let code = entities.first(where: { $0.kind == .code }) {
            list.append(.pasteEntityCode(code: code.value))
        }
        if !isMultiSelected,
           let item,
           OCRTaskCoordinator.shared.canRetry(item: item) {
            list.append(.retryOCR)
        }
        // Shown for any OCR-able image — even with auto-OCR off / no text yet.
        // Clicking runs OCR on demand (see QuickPanelView/MainWindowView).
        if !isMultiSelected,
           let item,
           (item.contentType == .image && item.imageData != nil) || (item.ocrText?.isEmpty == false) {
            list.append(.pasteOCR)
        }
        if !isMultiSelected,
           let item,
           let route = QuickLookHelper.shared.previewRoute(for: item, reveal: reveal) {
            list.append(.openInPreview(usesPreviewApp: route == .previewApp))
        }
        // File-based clips always offer "Show in Finder"; plain-text clips do too
        // when their content is itself an existing filesystem path.
        if let item, item.contentType.isFileBased || item.revealableFinderPath != nil {
            list.append(.showInFinder)
        }
        list.append(.copy)
        list.append(.addToRelay)
        let isPinned = isMultiSelected ? false : (item?.isPinned ?? false)
        let isSensitive = isMultiSelected ? false : (item?.isSensitive ?? false)
        if canEdit, !isMultiSelected, item?.isEditableText == true {
            list.append(.edit)
        }
        if canSplit, !isMultiSelected, let item, ClipSplit.canSplit(item) {
            list.append(.split)
        }
        list.append(.pin(isPinned: isPinned))
        list.append(.toggleSensitive(isSensitive: isSensitive))
        list.append(.delete)
        // Manual-trigger automation rules, appended after built-in actions so
        // they don't displace high-use commands (Paste, Copy, etc).
        for rule in manualRules {
            let displayName = rule.isBuiltIn ? L10n.tr(rule.name) : rule.name
            list.append(.runRule(ruleID: rule.ruleID, displayName: displayName))
        }
        return list
    }

    /// Digit shortcut to display next to a rule row (1-indexed). Only rules
    /// map to digits 1–5; earlier built-in commands keep their letter keys.
    private func digitForAction(at index: Int, in actions: [CommandAction]) -> String? {
        let action = actions[index]
        guard case .runRule = action else { return nil }
        let ruleIndex = actions[..<index].reduce(0) { count, a in
            if case .runRule = a { return count + 1 }
            return count
        }
        guard ruleIndex < Self.digitKeyCodes.count else { return nil }
        return String(ruleIndex + 1)
    }

    private func cmdEnterLabel(for item: ClipItem) -> String {
        // ⌘↩ 在所有条目上是同一件事：纯文本粘贴（文件类是粘贴路径）。链接条目也不
        // 例外——它整条就是 URL，粘纯文本和富文本去格式是同一个语义。
        switch item.contentType {
        case .text, .code, .color, .email, .phone, .mixed, .link:
            L10n.tr("cmd.pasteAsPlainText")
        case .image, .file, .document, .archive, .application, .video, .audio:
            L10n.tr("cmd.pastePath")
        }
    }

    private var paletteBody: some View {
        let rows = actions
        return VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.system(size: 14))
                    .frame(width: 16).foregroundStyle(.secondary)
                if filtering {
                    TextField(L10n.tr("cmd.search"), text: $query)
                        .accessibilityLabel(L10n.tr("cmd.search"))
                        .textFieldStyle(.plain)
                        .focused($filterFocused)
                        .onAppear { filterFocused = true }
                    Button { query = ""; filtering = false } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .accessibilityLabel(L10n.tr("quick.close"))
                    .buttonStyle(.plain)
                } else {
                    // 搜索框真正进入编辑态后，字母键不能触发粘贴或删除。
                    Button { filtering = true } label: {
                        Text(L10n.tr("cmd.search"))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .font(.system(size: 14))
            .padding(.horizontal, 10)
            .frame(height: 36)
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            if !rows.isEmpty, let item, !item.isGone, !isMultiSelected {
                                PaletteThumbnail(item: item)
                            }
                            Text(rows.isEmpty ? L10n.tr("empty.noResults") : paletteTitle)
                                .font(.system(size: 12)).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 11).padding(.bottom, 3).frame(height: 32)
                        .id(-1)
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, action in
                            commandRow(action: action, isSelected: selectedIndex == index,
                                       digit: digitForAction(at: index, in: rows))
                                .onTapGesture { execute(action) }
                                .onHover { if $0 { hoverSelect(index) } }
                                .id(index)
                                .opacity(entered ? 1 : 0.45)
                                .offset(y: entered ? 0 : (opensDown ? -5 : 5))
                                .animation(animate ? .timingCurve(0.22, 0.76, 0.2, 1,
                                    duration: Self.rowDuration(index: index, down: opensDown)).delay(entryDelay) : nil, value: entered)
                        }
                    }
                }
                .onChange(of: selectedIndex) { _, newValue in
                    if selectionFromHover { selectionFromHover = false; return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                        proxy.scrollTo(newValue == 0 ? -1 : newValue)
                    }
                }
                .onChange(of: query) {
                    selectedIndex = 0
                    selectionFromHover = false
                    proxy.scrollTo(-1, anchor: .top)
                }
            }
        }
        .padding(7)
        .frame(height: Self.cardHeight)
    }

    static let cardHeight: CGFloat = 7 + 36 + 32 + 7 * 36 + 7
    static func rowDuration(index: Int, down: Bool) -> Double {
        0.160 + 0.011 * Double(down ? min(index, 6) : max(0, 7 - index))
    }
    private var entryDelay: TimeInterval { embedded ? CommandPalettePanel.glassSettleDelay : 0 }

    private var animate: Bool {
        !reduceMotion && (!embedded || QuickPanelWindowController.shared.isLaunchAnimationEnabled)
    }

    var body: some View {
        paletteBody
            .blur(radius: animate && embedded ? (departing ? 3 : entered ? 0 : 5) : 0)
            .animation(animate ? .timingCurve(0.2, 0.68, 0.25, 1, duration: 0.177).delay(entryDelay) : nil, value: entered)
            .animation(animate ? .timingCurve(0.45, 0, 0.9, 0.65, duration: 0.15) : nil, value: departing)
            .modifier(StudioEntrance(kind: .popup, enabled: !embedded, elastic: true))
            .modifier(StudioTint())
            .modifier(PaletteChrome(embedded: embedded))
        .onAppear {
            entered = true
            pointerAtKeyboardMove = NSEvent.mouseLocation
            installKeyMonitor()
            installFlagsMonitor()
            loadEntities()
        }
        // 面板不关而换了条目（父视图带着新 item 重建）时 @State 不会重置，
        // 不重算就会拿上一条的链接 / 码去执行。
        .onChange(of: item?.itemID) { _, _ in selectedIndex = 0; loadEntities() }
        .onReceive(NotificationCenter.default.publisher(for: CommandPalettePanel.willClose)) { _ in
            if embedded { departing = true; removeKeyMonitor(); removeFlagsMonitor() }
        }
        .onDisappear {
            removeKeyMonitor()
            removeFlagsMonitor()
        }
    }

    /// 浮层顶部的标题：多选时报条数，单选时用条目标题，都拿不到就退回通用标题。
    private var paletteTitle: String {
        if isMultiSelected || item?.isGone == true || item?.isSensitive == true { return L10n.tr("cmd.title") }
        if let title = item?.displayTitle, !title.isEmpty { return title }
        return L10n.tr("cmd.title")
    }

    private func displayLabel(for action: CommandAction) -> String {
        let suffix = isOptionPressed ? L10n.tr("cmd.andNewLine") : ""
        switch action {
        case .zoom where enlargedLabel: return L10n.tr("quick.expandPreview")
        case .paste, .cmdEnter: return action.label + suffix
        default: return action.label
        }
    }

    func keycaps(for action: CommandAction, digit: String?) -> [String] {
        switch action {
        case .paste: ["↵"]
        case .copy: ["⌘", "C"]
        case .zoom: showsPreviewKey ? [L10n.tr("relay.settings.postPasteKey.space")] : []
        case .pin: ["⌘", "P"]
        case .delete: ["⌘", "⌫"]
        case .pick, .addToRelay, .panelSettings: []
        default: (action.shortcutKey ?? digit).map { [$0] } ?? []
        }
    }

    private func commandRow(action: CommandAction, isSelected: Bool, digit: String?) -> some View {
        let danger = action.isDestructive && isSelected
        let red = Color.pm(scheme == .dark ? 0xff918a : 0xa82721)
        return HStack(spacing: 11) {
            Image(systemName: action.icon)
                .font(.system(size: 14)).frame(width: 16)
                .foregroundStyle(danger ? red : isSelected ? accent.ink(dark: scheme == .dark) : Color.secondary)
            Text(displayLabel(for: action))
                .font(.system(size: 14)).foregroundStyle(danger ? red : Color.primary)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
            PanelKeycaps(keys: keycaps(for: action, digit: digit))
        }
        .padding(.horizontal, 10).frame(height: 36)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 11)
                    .fill(.primary.opacity(0.085))
                    .overlay(RoundedRectangle(cornerRadius: 11).fill(LinearGradient(
                        colors: [accent.color.opacity(0.17), .clear], startPoint: .leading, endPoint: .trailing)))
            }
        }
        .contentShape(Rectangle())
    }

    private func execute(_ action: CommandAction) {
        removeKeyMonitor()
        removeFlagsMonitor()
        onAction(action)
        onDismiss()
    }

    private func dismiss() {
        removeKeyMonitor()
        removeFlagsMonitor()
        onDismiss()
    }

    private func hoverSelect(_ index: Int) {
        let pointer = NSEvent.mouseLocation
        if let still = pointerAtKeyboardMove, still == pointer { return }
        pointerAtKeyboardMove = nil
        guard selectedIndex != index else { return }
        selectionFromHover = true
        selectedIndex = index
    }

    /// ↑↓ / ⌃P ⌃N, wrapping at both ends.
    private func moveSelection(by delta: Int) {
        guard !actions.isEmpty else { return }
        pointerAtKeyboardMove = NSEvent.mouseLocation
        selectedIndex = (selectedIndex + delta + actions.count) % actions.count
    }

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = Int(event.keyCode)
            let hasControl = event.modifierFlags.contains(.control)
            if code == 3, event.modifierFlags.contains(.command) {
                filtering = true
                filterFocused = true
                return nil
            }
            if (event.window?.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
            if !filtering && query.isEmpty {
                let command = event.modifierFlags.contains(.command)
                if command && code == 35, let pin = actions.first(where: { if case .pin = $0 { return true }; return false }) {
                    execute(pin); return nil
                }
                if command && code == 51 && actions.contains(.delete) { execute(.delete); return nil }
                if code == 49 && !command && showsPreviewKey && actions.contains(.zoom) {
                    if !event.isARepeat { execute(.zoom) }
                    return nil
                }
            }
            if filtering, ![53, 126, 125, 36].contains(code),
               !(event.modifierFlags.contains(.command) && (code == 40 || code == 13)) { return event }
            switch code {
            case 53: dismiss(); return nil // Esc
            case 40 where event.modifierFlags.contains(.command): dismiss(); return nil // Cmd+K
            case 13 where event.modifierFlags.contains(.command): dismiss(); return nil // Cmd+W
            case 126: // Up
                moveSelection(by: -1); return nil
            case 125: // Down
                moveSelection(by: 1); return nil
            case 35: // P
                if hasControl {
                    moveSelection(by: -1)
                    return nil
                }
                if let match = actions.first(where: { $0.keyCode == code }) {
                    execute(match); return nil
                }
                return event
            case 45: // N
                if hasControl {
                    moveSelection(by: 1)
                    return nil
                }
                return event
            case 36:
                let rows = actions
                if rows.indices.contains(selectedIndex) { execute(rows[selectedIndex]) }
                return nil
            default:
                if let match = actions.first(where: { $0.keyCode == code }) {
                    execute(match); return nil
                }
                // Digits 1–5 trigger the Nth manual-trigger rule inline.
                if let digitIndex = Self.digitKeyCodes.firstIndex(of: code) {
                    let ruleActions = actions.filter {
                        if case .runRule = $0 { return true }
                        return false
                    }
                    if digitIndex < ruleActions.count {
                        execute(ruleActions[digitIndex])
                        return nil
                    }
                }
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
    }

    /// 该扫哪些条目由 `TextEntityExtractor.entities(for:)` 判定（含敏感条目遮蔽），
    /// 这里只管多选时不扫。
    private func loadEntities() {
        guard !isMultiSelected, let item else {
            entities = []
            return
        }
        entities = TextEntityExtractor.entities(for: item)
    }

    private func installFlagsMonitor() {
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            isOptionPressed = event.modifierFlags.contains(.option)
            return event
        }
    }

    private func removeFlagsMonitor() {
        if let m = flagsMonitor { NSEvent.removeMonitor(m); flagsMonitor = nil }
    }
}

struct PanelKeycaps: View {
    let keys: [String]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                Text(key).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 4).frame(minWidth: 19, minHeight: 19)
                    .background(.primary.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
            }
        }.fixedSize()
    }
}

private struct PaletteThumbnail: View {
    let item: ClipItem
    @ViewBuilder var body: some View {
        if item.isSensitive {
            Image(systemName: "lock").frame(width: 17)
        } else if let data = item.imageData, let image = ImageCache.shared.thumbnail(for: data, key: item.itemID) {
            Image(nsImage: image).resizable().scaledToFill().frame(width: 17, height: 17)
                .clipShape(RoundedRectangle(cornerRadius: 5))
        } else if item.contentType == .color, let color = ColorConverter.parse(item.content) {
            RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: color.nsColor)).frame(width: 17, height: 17)
        } else {
            StudioGlyph(symbol: item.contentType.studioIcon, size: 14).frame(width: 17)
        }
    }
}
