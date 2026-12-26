import SwiftUI

/// A single host keeps both columns at the same origin, even before the first layout.
struct SettingsRoot: View {
    static let defaultSize = NSSize(width: 974, height: 660)
    static func initialSize(in visibleSize: NSSize) -> NSSize {
        NSSize(width: min(defaultSize.width, (visibleSize.width * 0.85).rounded()),
               height: min(defaultSize.height, (visibleSize.height * 0.75).rounded()))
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
        window.toolbarStyle = .unified
        window.toolbar = NSToolbar(identifier: "SettingsTrafficLights")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
    }

    @EnvironmentObject private var nav: SettingsNavigationModel
    @Environment(\.colorScheme) private var scheme
    @AppStorage("settingsAccent") private var accent = SettingsAccent.orange
    @AppStorage("appearanceMode") private var appearance = "system"

    @State private var showingSidebar = false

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
                    .padding(.leading, 8)
                    .padding(.trailing, 7)
                    .padding(.vertical, 8)
                    .frame(width: layout.sidebar)
            }
            VStack(spacing: 0) {
                titleBar(layout)
                SettingsDetail()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(palette.surface)
            .padding([.top, .trailing, .bottom], 1)
        }
        .background {
            LinearGradient(colors: palette.dark
                           ? [.pm(0x30303c), .pm(0x382c36)]
                           : [.pm(0xe7ebfb), .pm(0xebe9fb), .pm(0xffede5)],
                           startPoint: .topLeading, endPoint: .bottomLeading)
        }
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
                .buttonStyle(.plain)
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
                .buttonStyle(.plain)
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
            .buttonStyle(.plain)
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
        .buttonStyle(.plain)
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
         [.privacy, .data],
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
        case .appearance: ["theme", "theme.light", "theme.dark", "accent", "menuBar", "menuBarIconStyle"]
        case .shortcuts: ["doubleTap", "managerShortcut", "relayShortcut", "quickPanelShortcut"]
        case .quickPanel: ["quickPanelPresentation", "quickPanelShelfEdge", "quickPanelSecondaryRow", "imageLayout", "previewFontSize", "autoPaste", "singleClickPaste", "quickPanelTabTypes", "quickPanelPosition", "behavior"]
        case .preview: ["ocr", "ocr.enable", "ocr.markdown", "smsCode", "webPreview", "showLinkURL", "imageLinkPreview", "richTextPreview"]
        case .privacy: ["privacy.offlineMode", "privacy.sensitive", "privacy.analytics", "ignoredApps", "privacy.sensitiveHint"]
        case .aiAgents: ["aiAgents.master.detail", "aiAgents.sourceBlocklist"]
        case .aiService: ["aiService.model", "aiService.provider", "aiService.mode.local", "aiService.thinking", "aiService.timeout"]
        case .automation: ["automation.manage", "automation.enabled"]
        case .data: ["storage", "retentionDays"]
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
        case .data: keys += ["backup.section", "dataPorter.importExport", "storage.autoClean", "storage.optimize"]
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

    private var query: String { nav.search.trimmingCharacters(in: .whitespacesAndNewlines) }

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
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 0) {
                        ForEach(groups, id: \.self) { group in
                            if group != groups.first {
                                Rectangle().fill(palette.hairline).frame(height: 1)
                                    .padding(.vertical, layout.short ? 6 : 9).padding(.horizontal, 10)
                            }
                            VStack(spacing: 2) {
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
        .background {
            let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
            shape.fill(palette.dark ? Color.pm(0x222128).opacity(0.68) : Color.pm(0xf9f9fb).opacity(0.55))
                .overlay(shape.strokeBorder(.white.opacity(palette.dark ? 0.09 : 0.41)))
                .shadow(color: .black.opacity(0.035), radius: 7, y: 3)
        }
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
        .background(palette.ghost, in: RoundedRectangle(cornerRadius: 11))
        .overlay(RoundedRectangle(cornerRadius: 11)
            .strokeBorder(searching ? Color.blue : palette.hairline, lineWidth: searching ? 2 : 0.65))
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
                            let gradient = LinearGradient(colors: [.pm(tile.top), .pm(tile.bottom)],
                                                          startPoint: .top, endPoint: .bottom)
                            RoundedRectangle(cornerRadius: 6.5)
                                .fill(selected ? AnyShapeStyle(.white.opacity(0.21)) : AnyShapeStyle(gradient))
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
                        .foregroundStyle(selected ? .white : palette.muted)
                } else if category == .update && updater.updateAvailable {
                    Text("1").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white).frame(width: 17, height: 17).background(.red, in: Circle())
                }
            }
            .font(.system(size: 14, weight: selected ? .semibold : .medium))
            .foregroundStyle(selected ? .white : palette.ink)
            .padding(.horizontal, 9)
            .padding(.vertical, layout.short ? 4 : 6)
            .frame(minHeight: about ? 55 : (layout.short ? 34 : 37))
            .contentShape(Rectangle())
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 11)
                        .fill(palette.accent)
                        .overlay(RoundedRectangle(cornerRadius: 11).fill(
                            LinearGradient(colors: [.black.opacity(0.04), .black.opacity(0.145)],
                                           startPoint: .top, endPoint: .bottom)))
                } else if hovered == category {
                    RoundedRectangle(cornerRadius: 11).fill(palette.ghost)
                }
            }
        }
        .buttonStyle(.plain)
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
            .foregroundStyle(selected ? .white : palette.muted)
        }
    }
}
