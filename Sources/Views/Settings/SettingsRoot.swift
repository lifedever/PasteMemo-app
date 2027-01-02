import SwiftUI

/// A single host keeps both columns at the same origin, even before the first layout.
struct SettingsRoot: View {
    static let defaultSize = NSSize(width: 974, height: 660)
    static let minimumSize = NSSize(width: 480, height: 420)
    static func initialSize(in visibleSize: NSSize) -> NSSize {
        NSSize(width: max(minimumSize.width, min(defaultSize.width, (visibleSize.width * 0.85).rounded())),
               height: max(minimumSize.height, min(defaultSize.height, (visibleSize.height * 0.75).rounded())))
    }

    static let windowStyle: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

    static func controller<Content: View>(size: NSSize, rootView: Content) -> NSViewController {
        // A hosting view installed as the window's content view can add the unified
        // toolbar height to the frame on every SwiftUI layout pass. Let AppKit own
        // the frame, and resize the hosted subview with its parent instead.
        let controller = NSViewController()
        controller.view = NSView(frame: NSRect(origin: .zero, size: size))
        let host = NSHostingView(rootView: rootView)
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = controller.view.bounds
        host.autoresizingMask = [.width, .height]
        controller.view.addSubview(host)
        return controller
    }

    static func configure(_ window: NSWindow) {
        // Reserve the system title bar insets for the real traffic lights. The host
        // draws underneath it so changing toolbar metrics cannot move the content.
        (window as? CallbackWindow)?.editorShortcuts = ["f", "[", "]"]
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar(identifier: "SettingsTrafficLights")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        // Installing a unified toolbar changes AppKit’s frame-to-content insets.
        window.contentMinSize = minimumSize
    }

    @EnvironmentObject private var nav: SettingsNavigationModel
    @Environment(\.colorScheme) private var scheme
    @AppStorage("settingsAccent") private var accent = SettingsAccent.orange
    @AppStorage("appearanceMode") private var appearance = "system"

    @State private var showingSidebar = false
    @State private var scrolled = false
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        GeometryReader { geometry in
            let layout = SettingsLayout(width: geometry.size.width, height: geometry.size.height)
            columns(layout)
                .environment(\.settingsLayout, layout)
        }
        .ignoresSafeArea()
    }

    private func columns(_ layout: SettingsLayout) -> some View {
        let palette = SettingsPalette(dark: scheme == .dark, accent: accent.color)
        return HStack(spacing: 0) {
            if !layout.collapsed {
                SettingsSidebar()
                    .padding(.horizontal, layout.width <= 900 ? 3 : 8)
                    .padding(.vertical, 8)
                    .frame(width: layout.sidebar)
                    .background(SettingsBackdrop())
                    .overlay(alignment: .trailing) { palette.hairline.frame(width: 1) }
            }
            VStack(spacing: 0) {
                titleBar(layout)
                    .background {
                        if scrolled {
                            Rectangle().fill(.bar)
                                .overlay(alignment: .bottom) { palette.hairline.frame(height: 0.5) }
                                .allowsHitTesting(false)
                        }
                    }
                    .animation(reduce ? nil : .easeOut(duration: 0.13), value: scrolled)
                SettingsDetail()
                    .onPreferenceChange(SettingsScrolled.self) { scrolled = $0 }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.surface)
            .padding([.top, .trailing, .bottom], 1)
        }
        .background(palette.surface)
        .overlay(alignment: .leading) {
            if layout.collapsed && showingSidebar {
                Color.black.opacity(0.25).onTapGesture { showingSidebar = false }
                SettingsSidebar { showingSidebar = false }
                    .frame(width: 228)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 22))
                    .padding(8)
            }
        }
        .onChange(of: layout.collapsed) { showingSidebar = false }
        .environment(\.settingsPalette, palette)
        .environment(\.studioAccent, accent)
        .tint(accent.color)
        .foregroundStyle(palette.ink)
        .onChange(of: appearance) { AppDelegate.applyAppearance(appearance) }
    }

    private func titleBar(_ layout: SettingsLayout) -> some View {
        HStack(spacing: layout.collapsed ? 9 : 14) {
            if layout.collapsed {
                Button { showingSidebar.toggle() } label: {
                    Image(systemName: "sidebar.left")
                        .frame(width: 34, height: 34).settingsChip()
                }
                .accessibilityLabel(L10n.tr("menu.settings"))
                .buttonStyle(StudioPress(scale: 1.055, duration: 0.26))
                .padding(.leading, 84)
            }
            if !layout.collapsed || nav.canGoBack || nav.canGoForward {
                HStack(spacing: 0) {
                    arrow(back: true)
                    arrow(back: false)
                }
                .settingsChip()
            }
            Text(nav.title)
                .font(.system(size: 19, weight: .bold))
                .tracking(-0.35)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            if layout.collapsed && !showingSidebar {
                Button {
                    showingSidebar = true
                    nav.editingSearch = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 34, height: 34).settingsChip()
                }
                .buttonStyle(StudioPress(scale: 1.055, duration: 0.26))
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel(L10n.tr("settings.search"))
            }
            let target = scheme == .dark ? "light" : "dark"
            Button { appearance = target } label: {
                Image(systemName: scheme == .dark ? "sun.max" : "moon")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 34, height: 34)
                    .settingsChip()
            }
            .buttonStyle(StudioPress(scale: 1.055, duration: 0.26))
            .help(L10n.tr("settings.theme." + target))
            .accessibilityLabel(L10n.tr("settings.theme." + target))
        }
        .padding(.horizontal, layout.inset)
        .frame(height: layout.short || layout.width <= 900 ? 61 : 70)
        .background(WindowDragArea())
    }

    private func arrow(back: Bool) -> some View {
        let enabled = back ? nav.canGoBack : nav.canGoForward
        let title = L10n.tr(back ? "settings.nav.back" : "settings.nav.forward")
        return Button {
            if back { nav.goBack() } else { nav.goForward() }
        } label: {
            Image(systemName: back ? "chevron.backward" : "chevron.forward")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 35, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(StudioPress(scale: 0.89, duration: 0.26))
        .disabled(!enabled)
        .help(title)
        .accessibilityLabel(title)
        .keyboardShortcut(back ? "[" : "]", modifiers: .command)
    }
}

extension SettingsCategory {
    @MainActor static var sidebarGroups: [[Self]] {
        [[.general, .appearance, .shortcuts, .quickPanel, .preview],
         ProManager.AUTOMATION_ENABLED ? [.aiAgents, .aiService, .automation] : [.aiAgents, .aiService],
         [.privacy, .data, .mobileDevices],
         [.update, .sponsor]]
    }

    fileprivate var tile: (symbol: String, top: Int, bottom: Int) {
        switch self {
        case .general: ("gearshape", 0xa0a5b1, 0x686d7b)
        case .appearance: ("sun.max", 0xa283ff, 0x6552db)
        case .shortcuts: ("keyboard", 0x77899d, 0x404c64)
        case .quickPanel: ("sidebar.left", 0x59aeff, 0x126bf4)
        case .preview: ("text.viewfinder", 0x4fd4d2, 0x12a6aa)
        case .aiAgents: ("sparkles", 0xffb349, 0xff732b)
        case .aiService: ("cube", 0x939aff, 0x5355e9)
        case .automation: ("square.3.layers.3d", 0xd075f7, 0x9244df)
        case .privacy: ("lock.circle", 0x549efc, 0x2865d8)
        case .mobileDevices: ("iphone", 0x53c4de, 0x177693)
        case .data: ("externaldrive", 0x58d4a9, 0x13a66d)
        case .update: ("arrow.triangle.2.circlepath", 0x83b4f7, 0x5079df)
        case .sponsor: ("heart", 0xff7d9d, 0xff365e)
        case .about: ("info.circle", 0xff8877, 0xff6600)
        }
    }

    /// Search the translated labels, never the values of a user's fields.
    private var keywords: [String] {
        switch self {
        case .general: ["launchAtLogin", "clipboardMonitoring", "hideDockIcon", "language", "terminalApps", "sound", "diagnostics", "showGuide"]
        case .appearance: ["theme", "theme.light", "theme.dark", "accent", "menuBar", "menuBarIconStyle", "menuBar.leftClickAction"]
        case .shortcuts: ["doubleTap", "managerShortcut", "relayShortcut", "quickPanelShortcut"]
        case .quickPanel: ["quickPanelPresentation", "quickPanelShelfEdge", "quickPanelSecondaryRow", "imageLayout", "previewFontSize", "autoPaste", "singleClickPaste",
                           "addNewLine", "quickPanelLaunchAnimation", "quickPanelRememberFilter",
                           "imageGridDensity", "quickPanelTabTypes", "quickPanelPosition", "behavior"]
        case .preview: ["ocr", "ocr.enable", "ocr.markdown", "smsCode", "webPreview", "showLinkURL", "imageLinkPreview", "richTextPreview", "previewExecutesJavaScript", "ocr.auto"]
        case .privacy: ["privacy.offlineMode", "privacy.sensitive", "privacy.analytics", "ignoredApps", "privacy.sensitiveHint", "privacy.sensitiveRetention"]
        case .aiAgents: ["aiAgents.master.detail", "aiAgents.sourceBlocklist"]
        case .aiService: ["aiService.model", "aiService.provider", "aiService.mode.local", "aiService.thinking", "aiService.timeout",
                          "aiService.temperature", "aiService.mode.remote", "aiService.cli.preset",
                          "aiService.cli.executable", "aiService.cli.extraArgs", "aiService.cli.arguments",
                          "aiService.cli.outputKey", "aiService.test"]
        case .automation: ["automation.manage", "automation.enabled"]
        case .mobileDevices: []
        case .data: ["storage", "retentionDays", "search.sync"]
        case .update: ["includeBetaChannel", "autoInstallUpdates", "autoCheckUpdates"]
        case .sponsor: []
        case .about: ["currentVersion"]
        }
    }

    @MainActor
    func matches(_ query: String) -> Bool {
        if query.isEmpty || L10n.tr(titleKey).localizedCaseInsensitiveContains(query) { return true }
        var keys = keywords.map { "settings." + $0 }
        switch self {
        case .data:
            if "WebDAV".localizedCaseInsensitiveContains(query) { return true }
            keys += ["backup.section", "backup.destination", "backup.frequency", "backup.restore",
                     "backup.webdav.url", "dataPorter.importExport", "dataPorter.encrypt", "storage.autoClean", "storage.optimize"]
        case .mobileDevices:
            if "iPhone iPad".localizedCaseInsensitiveContains(query) { return true }
            keys += ["devices.mobile", "devices.features", "devices.download", "devices.direct", "devices.direct.hint", "devices.cloud", "devices.methods", "devices.pair", "devices.scan", "devices.paired", "devices.files", "files.choose"]
        case .appearance: keys += SettingsAccent.allCases.map { "settings.accent." + $0.rawValue }
        case .shortcuts: keys.append("relay.settings.pasteKey")
        case .about: keys += ["settings.aboutApp", "about.help", "about.license", "about.website", "menu.reportIssue"]
        case .sponsor: keys += ["sponsor.donate", "sponsor.feedback", "sponsor.star"]
        case .aiService: if "Base URL API Key".localizedCaseInsensitiveContains(query) { return true }
        default: break
        }
        return keys.contains { L10n.tr($0).localizedCaseInsensitiveContains(query) }
    }
}

private struct SettingsSidebar: View {
    @EnvironmentObject private var nav: SettingsNavigationModel
    @Environment(\.settingsPalette) private var palette
    @Environment(\.settingsLayout) private var layout
    @ObservedObject private var updater = UpdateChecker.shared
    var onSelect: () -> Void = {}
    @FocusState private var searching: Bool
    @State private var hovered: SettingsCategory?
    @Environment(\.studioAccent) private var accent

    private var query: String { nav.search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var metrics: SidebarMetrics {
        SidebarMetrics(height: layout.height, groups: SettingsCategory.sidebarGroups.map(\.count))
    }

    private var results: [[SettingsCategory]] {
        SettingsCategory.sidebarGroups.map { group in group.filter { $0.matches(query) } }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        let groups = results
        VStack(spacing: 0) {
            WindowDragArea().frame(height: layout.short ? 44 : 51)
            searchField.padding(.horizontal, 1).padding(.bottom, layout.short ? 9 : 13)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(groups, id: \.self) { group in
                            if group != groups.first {
                                Rectangle().fill(palette.hairline).frame(height: 1)
                                    .padding(.vertical, metrics.separator).padding(.horizontal, 10)
                            }
                            VStack(spacing: metrics.spacing) {
                                ForEach(group) { row($0).id($0) }
                            }
                        }
                        if groups.isEmpty && !SettingsCategory.about.matches(query) {
                            Text(L10n.tr("empty.noResults"))
                                .font(.system(size: 13))
                                .foregroundStyle(palette.muted)
                                .padding(.top, 18)
                        }
                    }
                    .padding(.top, 2)
                    .padding(.bottom, 4)
                }
                .onChange(of: nav.selection, initial: true) { proxy.scrollTo(nav.selection) }
            }
            if SettingsCategory.about.matches(query) { row(.about) }
        }
        .padding([.horizontal, .bottom], 10)
    }

    private var searchField: some View {
        let label = L10n.tr("settings.search")
        return HStack(spacing: 6) {
            // AppKit automatically starts editing the first text field when a window
            // opens. Create the editor only in response to a search action.
            Button { nav.editingSearch = true } label: {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").frame(width: 16)
                    if !nav.editingSearch {
                        Text(nav.search.isEmpty ? label : nav.search)
                            .foregroundStyle(nav.search.isEmpty ? palette.muted : palette.ink)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(height: 33)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(label)
            if nav.editingSearch {
                TextField(label, text: $nav.search, prompt: Text(label).foregroundColor(palette.muted))
                    .accessibilityLabel(label)
                    .textFieldStyle(.plain)
                    .foregroundStyle(palette.ink)
                    .focused($searching)
                    .onAppear { searching = true }
                    .onSubmit {
                        if let first = results.first?.first { select(first) }
                        else if SettingsCategory.about.matches(query) { select(.about) }
                    }
                    .onExitCommand { nav.endSearch() }
            }
            if !nav.search.isEmpty {
                Button { nav.search = ""; nav.editingSearch = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel(L10n.tr("action.cancel"))
            }
        }
        .onChange(of: searching) { if !searching { nav.editingSearch = false } }
        .onDisappear { nav.editingSearch = false }
        .font(.system(size: 13))
        .foregroundStyle(palette.muted)
        .padding(.horizontal, 10)
        .frame(height: 33)
        .background(palette.ghost, in: Capsule())
        .overlay(Capsule().strokeBorder(searching ? palette.accent.opacity(0.7) : palette.hairline,
                                        lineWidth: searching ? 2 : 0.65))
    }

    private func select(_ category: SettingsCategory) {
        nav.select(category)
        onSelect()
    }

    private func row(_ category: SettingsCategory) -> some View {
        let selected = category == nav.selection
        let about = category == .about
        let tile = category.tile
        return Button { select(category) } label: {
            HStack(spacing: 10) {
                if about {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 37, height: 37).scaleEffect(1.18)
                    SettingsAboutLabel(selected: selected)
                } else {
                    Image(systemName: tile.symbol)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 23, height: 23)
                        .background {
                            let shape = RoundedRectangle(cornerRadius: 6.5)
                            let colors: [Color] = selected
                                ? [.pm(accent.paper.top), palette.accent, .pm(accent.paper.bottom)]
                                : [.pm(tile.top), .pm(tile.bottom)]
                            shape.fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottom))
                                .saturation(selected ? 1 : 0.71)
                                .overlay(shape.strokeBorder(.white.opacity(0.24), lineWidth: 0.6))
                        }
                    let title = L10n.tr(category.titleKey)
                    ViewThatFits(in: .horizontal) {
                        Text(title).fixedSize(horizontal: true, vertical: false)
                        Text(title)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                if about {
                    Image(systemName: "chevron.right").font(.system(size: 11))
                        .foregroundStyle(palette.muted)
                } else if category == .update && updater.updateAvailable {
                    Text("1").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 17, height: 17).background(.red, in: Circle())
                }
            }
            .font(.system(size: 14, weight: selected ? .semibold : .medium))
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, max(2, (metrics.row - 24) / 2))
            .frame(minHeight: about ? 55 : metrics.row)
            .contentShape(Rectangle())
            .background {
                SidebarHighlight(category: category, selected: nav.selection, stride: metrics.row + metrics.spacing, accent: accent)
                if !selected && hovered == category {
                    RoundedRectangle(cornerRadius: 13).fill(palette.ghost)
                }
            }
        }
        .buttonStyle(StudioPress(scale: 0.97, duration: 0.16))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { inside in hovered = inside ? category : nil }
    }
}

struct SettingsAboutLabel: View {
    @Environment(\.settingsPalette) private var palette
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("PasteMemo").bold().lineLimit(1)
            ViewThatFits(in: .horizontal) {
                Text(L10n.tr("settings.aboutApp")).fixedSize(horizontal: true, vertical: false)
                Text(L10n.tr("settings.about")).minimumScaleFactor(0.8)
            }
            .font(.system(size: 12))
            .lineLimit(1)
            .foregroundStyle(palette.muted)
        }
    }
}


struct SettingsBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        return view
    }
    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private struct SidebarHighlight: View {
    let category: SettingsCategory
    let selected: SettingsCategory
    let stride: CGFloat
    let accent: SettingsAccent
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var travel: CGFloat = 0
    @State private var pulse = false

    var body: some View {
        ZStack {
            if selected == category {
                StudioSelection(accent: accent, radius: 13, glass: true)
            }
        }
        .keyframeAnimator(initialValue: CGFloat(0), trigger: pulse) { [travel] content, t in
            content.offset(y: travel * t)
                .scaleEffect(x: 1 - 0.01 * t, y: 1 - 0.07 * t)
                .opacity(1 - 0.52 * max(0, t))
        } keyframes: { _ in
            MoveKeyframe(CGFloat(1))
            CubicKeyframe(CGFloat(-0.04), duration: 0.17)
            CubicKeyframe(CGFloat(0), duration: 0.14)
        }
        .onChange(of: selected) { old, new in
            guard new == category, !reduce else { return }
            let order = SettingsCategory.sidebarGroups.flatMap { $0 } + [.about]
            if let from = order.firstIndex(of: old), let to = order.firstIndex(of: new) {
                travel = min(54, max(-54, CGFloat(from - to) * stride))
                pulse.toggle()
            }
        }
        .allowsHitTesting(false)
    }
}
