import SwiftUI
import SwiftData
import ServiceManagement
import Carbon

/// 设置窗口详情区。
struct SettingsDetail: View {
    @EnvironmentObject private var nav: SettingsNavigationModel
    /// 数据页和它推进去的两个存储页共用：扫描结果、筛选条件在页面之间来回时保留。
    @StateObject private var storage = StorageModel()
    @Environment(\.accessibilityReduceMotion) private var reduce
    private struct Page: Equatable {
        var category: SettingsCategory
        var subpage: SettingsSubpage?
    }

    var body: some View {
        content
            .keyframeAnimator(initialValue: CGFloat(0), trigger: Page(category: nav.selection, subpage: nav.subpage)) { [reduce] view, t in
                let progress = reduce ? 0 : t
                view.opacity(1 - Double(progress) * 0.8)
                    .scaleEffect(1 - progress * 0.01)
                    .offset(y: progress * 3)
            } keyframes: { _ in
                MoveKeyframe(CGFloat(1))
                CubicKeyframe(CGFloat(0), duration: 0.19)
            }
            .environmentObject(storage)
            // 删除、转换跑完前不让关；三个存储页共用这一个
            .sheet(isPresented: Binding(get: { storage.job != nil }, set: { _ in })) {
                if let job = storage.job { StorageJobSheet(job: job) }
            }
    }

    @ViewBuilder
    private var content: some View {
        if nav.selection == .data, let subpage = nav.subpage {
            switch subpage {
            case .storageManage: StorageManagePane()
            case .storageGroup(let key): StorageGroupPane(key: key)
            }
        } else {
            detailView(for: nav.selection)
        }
    }

    @ViewBuilder
    private func detailView(for category: SettingsCategory) -> some View {
        switch category {
        case .general: GeneralPane()
        case .appearance: AppearancePane()
        case .quickPanel: QuickPanelPane()
        case .preview: PreviewPane()
        case .shortcuts: ShortcutsTab()
        case .privacy: PrivacyTab()
        case .aiAgents: AIAgentIntegrationView()
        case .aiService: AIServicePane()
        case .automation: AutomationTab()
        case .data: DataPane()
        case .mobileDevices: PhoneLinkSettings()
        case .sponsor: SponsorTab()
        case .update: UpdatePane()
        case .about: AboutTab()
        }
    }
}

// MARK: - Settings Category

enum SettingsCategory: String, CaseIterable, Identifiable, Hashable {
    case general, appearance, quickPanel, preview
    case shortcuts, privacy, aiAgents, aiService, automation, data, mobileDevices
    case sponsor, update, about

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .general: return "settings.general"
        case .appearance: return "settings.appearance"
        case .quickPanel: return "settings.quickPanel"
        case .preview: return "settings.previewRecognition"
        case .shortcuts: return "settings.shortcuts"
        case .privacy: return "settings.privacy"
        case .aiAgents: return "settings.tab.aiAgents"
        case .aiService: return "settings.aiService"
        case .automation: return "settings.automation"
        case .data: return "dataPorter.section"
        case .mobileDevices: return "settings.mobileDevices"
        case .sponsor: return "settings.sponsor"
        case .update: return "settings.update"
        case .about: return "settings.about"
        }
    }
}

// MARK: - SMS Code Section

/// 短信验证码：开关(默认关) + 完全磁盘访问权限引导。嵌在「预览与识别」页。
struct SMSCodeSection: View {
    @AppStorage(SMSCodeWatcher.enabledKey) private var smsCodeEnabled = false
    @ObservedObject private var smsWatcher = SMSCodeWatcher.shared

    var body: some View {
        SettingsGroup {
            Toggle(L10n.tr("settings.smsCode.enabled"), isOn: $smsCodeEnabled)
                .onChange(of: smsCodeEnabled) {
                    // 默认关闭;打开时才启动 watcher,由它检测完全磁盘访问权限
                    // 并通过 hasFullDiskAccess 驱动下面的授权引导行。
                    if smsCodeEnabled {
                        SMSCodeWatcher.shared.startIfEnabled()
                    } else {
                        SMSCodeWatcher.shared.stop()
                    }
                }
            if smsCodeEnabled {
                if smsWatcher.hasFullDiskAccess {
                    Label(L10n.tr("settings.smsCode.granted"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.callout)
                } else {
                    HStack {
                        Label(L10n.tr("settings.smsCode.needsFDA"), systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.callout)
                        Spacer()
                        Button(L10n.tr("settings.smsCode.openSettings")) {
                            openFullDiskAccessSettings()
                        }
                        .pointerCursor()
                    }
                }
            }
        } header: {
            Text(L10n.tr("settings.smsCode"))
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                footerRow("info.circle", Text(L10n.tr("settings.smsCode.description")))
                footerRow("iphone", Text(L10n.tr("settings.smsCode.hint")))
                footerRow("exclamationmark.bubble", Text(feedbackLine))
            }
            .font(.footnote)
        }
    }

    /// Feedback sentence with an inline tappable link — built as AttributedString
    /// so the link keeps its accent color inside the secondary-styled footer.
    private var feedbackLine: AttributedString {
        let line = AttributedString(L10n.tr("settings.smsCode.feedback") + " ")
        var link = AttributedString(L10n.tr("settings.smsCode.feedbackLink"))
        link.link = URL(string: "https://github.com/lifedever/PasteMemo-app/issues")
        link.foregroundColor = Color.accentColor
        return line + link
    }

    private func footerRow(_ icon: String, _ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .center)
            text
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func openFullDiskAccessSettings() {
        // 先触发一次 TCC 登记,让 PasteMemo 出现在完全磁盘访问列表里(开关关闭),
        // 用户不用再点「+」手动找 App。
        SMSCodeWatcher.registerInFullDiskAccessPane()
        guard let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
        ) else { return }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - General Pane

struct GeneralPane: View {
    @AppStorage("launchAtLogin") private var launchAtLogin = false
    @AppStorage("hideDockIcon") private var hideDockIcon = false
    @State private var showHideDockConfirm = false
    // 默认值必须与 SoundManager.isEnabled 的兜底一致（false），否则界面显示开、播放层读到关
    @AppStorage("soundEnabled") private var soundEnabled = false
    @AppStorage("copySoundName") private var copySoundName = "custom:sound2"
    @AppStorage("pasteSoundName") private var pasteSoundName = "custom:sound1"
    @AppStorage("clipboardMonitoringEnabled") private var clipboardMonitoringEnabled = true
    @ObservedObject private var languageManager = LanguageManager.shared
    @State private var previousLanguage = LanguageManager.shared.current

    var body: some View {
        SettingsPage(top: 0) {
            MonitoringBanner(enabled: $clipboardMonitoringEnabled)
            SettingsGroup(L10n.tr("settings.startup")) {
                Toggle(L10n.tr("settings.launchAtLogin"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) {
                        if launchAtLogin {
                            try? SMAppService.mainApp.register()
                        } else {
                            try? SMAppService.mainApp.unregister()
                        }
                    }
                Toggle(isOn: Binding(
                    get: { hideDockIcon },
                    set: { newValue in
                        if newValue {
                            showHideDockConfirm = true
                        } else {
                            hideDockIcon = false
                            NSApp.setActivationPolicy(.regular)
                            NSApp.activate(ignoringOtherApps: true)
                        }
                    }
                )) {
                    SettingsLabel("settings.hideDockIcon", "settings.hideDockIcon.hint")
                }
                .alert(L10n.tr("settings.hideDockIcon.confirm.title"), isPresented: $showHideDockConfirm) {
                    Button(L10n.tr("settings.hideDockIcon.confirm.ok")) {
                        hideDockIcon = true
                        for window in NSApp.windows where window.isVisible && window.canBecomeMain {
                            window.close()
                        }
                        NSApp.setActivationPolicy(.accessory)
                    }
                    Button(L10n.tr("action.cancel"), role: .cancel) {}
                } message: {
                    Text(L10n.tr("settings.hideDockIcon.confirm.message"))
                }
                SettingsPicker("settings.language", selection: $languageManager.current,
                               choices: L10n.supportedLanguages.map(\.code)) { code in
                    L10n.supportedLanguages.first { $0.code == code }?.name ?? code
                }
                .onChange(of: languageManager.current) {
                    guard languageManager.current != previousLanguage else { return }
                    previousLanguage = languageManager.current
                    showLanguageRestartAlert()
                }
            }

            SettingsGroup(L10n.tr("settings.sound")) {
                Toggle(L10n.tr("settings.sound.enabled"), isOn: $soundEnabled)
                if soundEnabled {
                    soundPicker(
                        label: L10n.tr("settings.sound.copy"),
                        selection: $copySoundName
                    )
                    soundPicker(
                        label: L10n.tr("settings.sound.paste"),
                        selection: $pasteSoundName
                    )
                }
            }

            TerminalAppsSection()

            HStack {
                Button(action: showOnboardingWindow) {
                    Label(L10n.tr("settings.showGuide"), systemImage: "book")
                }
                Spacer()
                Button { DiagnosticLog.exportLog() } label: {
                    Label(L10n.tr("settings.diagnostics.export"),
                          systemImage: DiagnosticLog.isHealthy ? "square.and.arrow.down" : "exclamationmark.triangle")
                }
            }
            .padding(.horizontal, 4)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .buttonStyle(.plain)
        }
    }

    private func soundPicker(label: String, selection: Binding<String>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Picker(label, selection: selection) {
                Section(L10n.tr("settings.sound.section.custom")) {
                    ForEach(SoundManager.CUSTOM_SOUNDS, id: \.storageKey) { source in
                        Text(source.displayName).tag(source.storageKey)
                    }
                }
                Section(L10n.tr("settings.sound.section.system")) {
                    ForEach(SoundManager.SYSTEM_SOUNDS, id: \.storageKey) { source in
                        Text(source.displayName).tag(source.storageKey)
                    }
                }
            }
            .labelsHidden()
            .fixedSize()
            Button {
                SoundManager.preview(.from(storageKey: selection.wrappedValue))
            } label: {
                Image(systemName: "play.circle")
            }
            .buttonStyle(.borderless)
            .pointerCursor()
        }
        .onChange(of: selection.wrappedValue) {
            SoundManager.preview(.from(storageKey: selection.wrappedValue))
        }
    }

    private func showLanguageRestartAlert() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("settings.language.restart_title")
        alert.informativeText = L10n.tr("settings.language.restart_message")
        alert.addButton(withTitle: L10n.tr("settings.language.restart_now"))
        alert.addButton(withTitle: L10n.tr("settings.language.restart_later"))
        if alert.runModal() == .alertFirstButtonReturn {
            relaunchApp()
        }
    }

    private func relaunchApp() {
        let path = Bundle.main.bundleURL.path
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 1 && open \"\(path)\""]
        task.launch()
        AppDelegate.shouldReallyQuit = true
        NSApp.terminate(nil)
    }
}

// MARK: - Appearance Pane

struct SettingsAccentPicker: View {
    @Environment(\.settingsLayout) private var layout
    @Binding var accent: SettingsAccent

    var body: some View {
        HStack(spacing: layout.small ? 10 : 13) {
            ForEach(SettingsAccent.allCases, id: \.self) { choice in
                let selected = choice == accent
                let title = L10n.tr("settings.accent." + choice.rawValue)
                Button { accent = choice } label: {
                    AccentSwatch(choice: choice)
                        .frame(width: layout.small ? 22 : 25, height: layout.small ? 22 : 25)
                        .overlay(Circle().strokeBorder(.white.opacity(0.22), lineWidth: 0.7))
                        .overlay {
                            if selected {
                                Circle().strokeBorder(choice.color, lineWidth: 2).padding(-4)
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .bold)).foregroundStyle(choice == .nativeClear ? Color.primary : .white)
                            }
                        }
                }
                .buttonStyle(StudioPress(scale: 0.94, duration: 0.16))
                .modifier(StudioHover(zoom: 1.09))
                .accessibilityLabel(title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .help(title)
            }
        }
        // SettingsGroup 会裁切行内容，首尾给选中圈外扩的 4 pt 和悬停放大留出空间。
        .padding(.horizontal, 6)
    }
}

struct AppearancePane: View {
    @Environment(\.settingsLayout) private var layout
    @AppStorage("appearanceMode") private var appearanceMode = "system"
    @AppStorage("menuBarIconStyle") private var menuBarIconStyle = "outline"
    @AppStorage(MenuBarLeftClickAction.storageKey) private var menuBarLeftClickActionRaw = MenuBarLeftClickAction.menu.rawValue

    @AppStorage("settingsAccent") private var accent = SettingsAccent.orange

    var body: some View {
        SettingsPage {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.tr("settings.theme"))
                        .font(.system(size: 14, weight: .semibold))
                    Spacer()
                    AppearanceGuideButton()
                }
                .frame(minHeight: 20).padding(.horizontal, 5)
                HStack(alignment: .top, spacing: layout.small ? 10 : 16) {
                    ForEach(["system", "light", "dark"], id: \.self) { mode in
                        Button { appearanceMode = mode } label: {
                            VStack(spacing: 10) {
                                ThemeThumbnail(mode: mode, selected: appearanceMode == mode)
                                Text(L10n.tr("settings.theme." + mode))
                                    .font(.system(size: 13)).frame(minHeight: 18)
                            }
                        }
                        .buttonStyle(StudioPress(scale: 0.97, duration: 0.16))
                        .modifier(StudioHover(lift: 2))
                        .accessibilityAddTraits(appearanceMode == mode ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 20).padding(.top, 19).padding(.bottom, 13)
                .settingsCard()
            }
            SettingsGroup {
                HStack {
                    Text(L10n.tr("settings.accent"))
                    Spacer()
                    ViewThatFits(in: .horizontal) {
                        Text(L10n.tr("settings.accent." + accent.rawValue))
                            .font(.system(size: 13)).foregroundStyle(.secondary).fixedSize()
                        EmptyView()
                    }
                    .accessibilityHidden(true)
                    SettingsAccentPicker(accent: $accent)
                }
            }
            SettingsGroup(L10n.tr("settings.menuBar")) {
                HStack {
                    Text(L10n.tr("settings.menuBarIconStyle"))
                    Spacer()
                    SettingsSegments(selection: $menuBarIconStyle, choices: ["outline", "filled"]) { style in
                        HStack(spacing: 5) {
                            if let image = PasteMemoApp.menuBarIconPreview(filled: style == "filled") {
                                Image(nsImage: image).resizable().scaledToFit().frame(width: 15, height: 15)
                            }
                            Text(L10n.tr("settings.menuBarIconStyle." + style))
                        }
                    }
                }
                HStack {
                    SettingsLabel("settings.menuBar.leftClickAction", "settings.menuBar.leftClickAction.help")
                    Spacer()
                    SettingsPicker("settings.menuBar.leftClickAction", selection: $menuBarLeftClickActionRaw,
                                   choices: MenuBarLeftClickAction.allCases.map(\.rawValue), hideTitle: true) { raw in
                        L10n.tr((MenuBarLeftClickAction(rawValue: raw) ?? .menu).l10nKey)
                    }
                }
            }
        }
    }
}

// MARK: - Shortcuts Tab

struct ShortcutsTab: View {
    @ObservedObject private var hotkeyManager = HotkeyManager.shared
    private var relayManager: RelayManager { RelayManager.shared }
    @AppStorage("hotkeyKeyCode") private var hotkeyKeyCode = 0x09
    @AppStorage("hotkeyModifiers") private var hotkeyModifiers = cmdKey | shiftKey
    @AppStorage("managerHotkeyKeyCode") private var managerKeyCode = -1
    @AppStorage("managerHotkeyModifiers") private var managerModifiers = -1
    @AppStorage("managerHotkeyGlobalEnabled") private var managerHotkeyGlobalEnabled = true
    @AppStorage("relayHotkeyKeyCode") private var relayKeyCode = -1
    @AppStorage("relayHotkeyModifiers") private var relayModifiers = -1
    @AppStorage("relayPasteKeyCode") private var relayPasteKeyCode = 0x09
    @AppStorage("relayPasteModifiers") private var relayPasteModifiers = controlKey
    @AppStorage("doubleTapEnabled") private var doubleTapEnabled = false
    @AppStorage("doubleTapModifier") private var doubleTapModifier = 0

    var body: some View {
        SettingsPage {
            // 按「快捷键作用的对象」分组：快捷面板 / 管理器窗口 / 接力。
            // 每组的提示文字紧跟所属条目，避免所有行挤在一个分区里读不出归属。
            SettingsGroup(L10n.tr("settings.shortcuts.section.quickPanel")) {
                HStack {
                    Text(L10n.tr("settings.quickPanelShortcut"))
                    Spacer()
                    ShortcutRecorder(keyCode: $hotkeyKeyCode, modifiers: $hotkeyModifiers, showKeyCaps: true, onChanged: applyShortcut)
                    ShortcutClearButton {
                        hotkeyManager.clearShortcut()
                        hotkeyKeyCode = -1
                        hotkeyModifiers = -1
                    }
                }

                // 双击修饰键走 DoubleTapDetector → toggleQuickPanel，和上面的面板快捷键
                // 是同一个目标的两种唤起方式，所以放在同一组。
                Toggle(L10n.tr("settings.doubleTap"), isOn: $doubleTapEnabled)
                    .onChange(of: doubleTapEnabled) {
                        DoubleTapDetector.shared.restart()
                    }
                if doubleTapEnabled {
                    SettingsPicker("settings.doubleTap.modifier", selection: $doubleTapModifier,
                                   choices: DoubleTapModifier.allCases.map(\.rawValue)) {
                        (DoubleTapModifier(rawValue: $0) ?? .command).label
                    }
                    .onChange(of: doubleTapModifier) {
                        DoubleTapDetector.shared.restart()
                    }
                }
            }

            SettingsGroup(L10n.tr("settings.shortcuts.section.manager")) {
                HStack {
                    Text(L10n.tr("settings.managerShortcut"))
                    Spacer()
                    ShortcutRecorder(keyCode: $managerKeyCode, modifiers: $managerModifiers, showKeyCaps: true, onChanged: applyManagerShortcut)
                    ShortcutClearButton {
                        hotkeyManager.clearManagerShortcut()
                        managerKeyCode = -1
                        managerModifiers = -1
                    }
                }

                Toggle(isOn: $managerHotkeyGlobalEnabled) {
                    SettingsLabel("settings.managerShortcut.global", "settings.managerShortcut.scopeHint")
                }
                .onChange(of: managerHotkeyGlobalEnabled) {
                    hotkeyManager.updateManagerHotkeyGlobalEnabled(managerHotkeyGlobalEnabled)
                }
            }

            SettingsGroup(L10n.tr("settings.shortcuts.section.relay")) {
                HStack {
                    Text(L10n.tr("settings.relayShortcut"))
                    Spacer()
                    ShortcutRecorder(keyCode: $relayKeyCode, modifiers: $relayModifiers, showKeyCaps: true, onChanged: applyRelayShortcut)
                    ShortcutClearButton {
                        hotkeyManager.clearRelayShortcut()
                        relayKeyCode = -1
                        relayModifiers = -1
                    }
                }

                // 接力粘贴快捷键（接力浮窗内逐条粘贴用，默认 ⌃V）。RelayHotkeyHandler 在
                // 每次 start() 时重读 UserDefaults，所以接力运行中不允许改，暂停/退出后生效。
                HStack {
                    Text(L10n.tr("relay.settings.pasteKey"))
                    Spacer()
                    ShortcutRecorder(keyCode: $relayPasteKeyCode, modifiers: $relayPasteModifiers, showKeyCaps: true)
                        .disabled(relayManager.isActive && !relayManager.isPaused)
                }
                Text(relayManager.isActive && !relayManager.isPaused
                    ? L10n.tr("relay.settings.pauseToChange")
                    : L10n.tr("relay.settings.pasteKeyNote"))
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func applyShortcut() {
        HotkeyManager.shared.updateShortcut(keyCode: hotkeyKeyCode, modifiers: hotkeyModifiers)
    }

    private func applyManagerShortcut() {
        HotkeyManager.shared.updateManagerShortcut(keyCode: managerKeyCode, modifiers: managerModifiers)
    }

    private func applyRelayShortcut() {
        HotkeyManager.shared.updateRelayShortcut(keyCode: relayKeyCode, modifiers: relayModifiers)
    }
}

// MARK: - Quick Panel Pane

struct QuickPanelPane: View {
    @AppStorage("quickPanelAutoPaste") private var quickPanelAutoPaste = true
    @AppStorage(QuickPanelSettings.singleClickPasteKey) private var singleClickPaste = false
    @AppStorage("addNewLineAfterPaste") private var addNewLineAfterPaste = false
    @AppStorage(QuickPanelSettings.launchAnimationEnabledKey) private var quickPanelLaunchAnimationEnabled = true
    @AppStorage(QuickPanelSettings.secondaryRowKey) private var quickPanelSecondaryRow = QuickPanelSecondaryRow.types
    @AppStorage(QuickPanelSettings.rememberLastFilterKey) private var quickPanelRememberLastFilter = false
    @AppStorage(QuickPanelSettings.imageLayoutKey) private var quickPanelImageLayout = QuickPanelImageLayout.list
    @AppStorage(QuickPanelSettings.hiddenTabTypesKey) private var quickPanelHiddenTabTypes = ""
    @AppStorage(QuickPanelSettings.tabOrderKey) private var quickPanelTabOrder = ""
    /// 拖拽期间的临时顺序。直接绑 @AppStorage 会让每次 dropEntered 都写一遍
    /// UserDefaults，拖一趟下来几十次写盘。
    @State private var tabOrder: [QuickPanelTabItem] = QuickPanelSettings.resolvedTabItems(
        from: UserDefaults.standard.string(forKey: QuickPanelSettings.tabOrderKey) ?? ""
    )
    @State private var draggingTab: QuickPanelTabItem?
    @AppStorage(QuickPanelSettings.imageGridDensityKey) private var quickPanelImageGridDensity = QuickPanelImageGridDensity.medium
    @AppStorage(QuickPanelSettings.previewFontSizeKey) private var quickPanelPreviewFontSize = QuickPanelPreviewFontSize.defaultPoints
    @AppStorage(QuickPanelPositionSettings.modeKey) private var quickPanelPositionMode = QuickPanelPositionMode.screenCenter.rawValue
    @AppStorage(QuickPanelPositionSettings.screenTargetKey) private var quickPanelScreenTarget = QuickPanelScreenTarget.active.rawValue
    @AppStorage(QuickPanelPositionSettings.specifiedScreenIDKey) private var quickPanelSpecifiedScreenID = ""
    @AppStorage(QuickPanelSettings.presentationKey) private var quickPanelPresentation = QuickPanelPresentation.window
    @AppStorage(QuickPanelSettings.shelfEdgeKey) private var quickPanelShelfEdge = QuickPanelShelfEdge.auto

    private var isShelfPresentation: Bool {
        quickPanelPresentation == .shelf
    }

    private var screenOptions: [ScreenOption] { ScreenLocator.options() }
    private var currentPositionMode: QuickPanelPositionMode {
        QuickPanelPositionMode(rawValue: quickPanelPositionMode) ?? .remembered
    }
    private var currentScreenTarget: QuickPanelScreenTarget {
        QuickPanelScreenTarget(rawValue: quickPanelScreenTarget) ?? .active
    }

    private var previewFontSizeSelection: Binding<Int> {
        Binding(
            get: { QuickPanelPreviewFontSize.resolved(quickPanelPreviewFontSize) },
            set: { quickPanelPreviewFontSize = $0 }
        )
    }

    @State private var showTabs = false

    var body: some View {
        SettingsPage(top: 0) {
            QuickPanelPreview(shelf: isShelfPresentation,
                              listOnly: quickPanelPresentation == .list,
                              top: quickPanelShelfEdge == .top,
                              animate: quickPanelLaunchAnimationEnabled)
            SettingsGroup {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.tr("settings.quickPanelPresentation"))
                        Spacer()
                        AppearanceGuideButton()
                    }
                    ForEach(QuickPanelPresentation.allCases, id: \.self) { option in
                        Button {
                            quickPanelPresentation = option
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: option.symbol).font(.system(size: 21)).frame(width: 35)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(L10n.tr(option.titleKey)).fontWeight(.medium)
                                    Text(L10n.tr(option.titleKey + ".hint")).font(.callout).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: option == quickPanelPresentation ? "record.circle.fill" : "circle")
                                    .foregroundStyle(option == quickPanelPresentation ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                            }
                            .padding(10)
                            .background(.tint.opacity(option == quickPanelPresentation ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 14))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(StudioPress())
                        .accessibilityAddTraits(option == quickPanelPresentation ? .isSelected : [])
                    }
                }
                if isShelfPresentation {
                    SettingsPicker("settings.quickPanelShelfEdge", selection: $quickPanelShelfEdge,
                                   choices: QuickPanelShelfEdge.allCases) {
                        L10n.tr($0.titleKey)
                    }
                } else {
                    HStack {
                        Text(L10n.tr("settings.quickPanelPosition"))
                        Spacer()
                        Menu {
                            positionMenuItem(
                                title: L10n.tr(QuickPanelPositionMode.cursor.titleKey),
                                isSelected: currentPositionMode == .cursor
                            ) {
                                selectQuickPanelPosition(.cursor)
                            }

                            positionMenuItem(
                                title: L10n.tr(QuickPanelPositionMode.menuBarIcon.titleKey),
                                isSelected: currentPositionMode == .menuBarIcon
                            ) {
                                selectQuickPanelPosition(.menuBarIcon)
                            }

                            positionMenuItem(
                                title: L10n.tr(QuickPanelPositionMode.windowCenter.titleKey),
                                isSelected: currentPositionMode == .windowCenter
                            ) {
                                selectQuickPanelPosition(.windowCenter)
                            }

                            Menu(L10n.tr(QuickPanelPositionMode.screenCenter.titleKey)) {
                                positionMenuItem(
                                    title: L10n.tr("settings.quickPanelTargetScreen.active"),
                                    isSelected: currentPositionMode == .screenCenter && currentScreenTarget == .active
                                ) {
                                    selectQuickPanelPosition(.screenCenter, screenTarget: .active)
                                }

                                ForEach(screenOptions) { screen in
                                    positionMenuItem(
                                        title: screen.name,
                                        isSelected: currentPositionMode == .screenCenter
                                            && currentScreenTarget == .specified
                                            && quickPanelSpecifiedScreenID == screen.id
                                    ) {
                                        selectQuickPanelPosition(.screenCenter, screenTarget: .specified, screenID: screen.id)
                                    }
                                }
                            }

                            positionMenuItem(
                                title: L10n.tr(QuickPanelPositionMode.remembered.titleKey),
                                isSelected: currentPositionMode == .remembered
                            ) {
                                selectQuickPanelPosition(.remembered)
                            }
                        } label: {
                            SettingsMenuLabel(value: currentPositionTitle)
                        }
                        .settingsMenu()
                    }
                }
                SettingsPicker("settings.quickPanelSecondaryRow", selection: $quickPanelSecondaryRow,
                               choices: QuickPanelSecondaryRow.allCases) {
                    L10n.tr($0.titleKey)
                }
                if !isShelfPresentation {
                    SettingsPicker("settings.imageLayout", selection: $quickPanelImageLayout,
                                   choices: QuickPanelImageLayout.allCases) {
                        L10n.tr($0.titleKey)
                    }
                    if quickPanelImageLayout == .grid {
                        SettingsPicker("settings.imageGridDensity", selection: $quickPanelImageGridDensity,
                                       choices: QuickPanelImageGridDensity.allCases) {
                            L10n.tr($0.titleKey)
                        }
                    }
                }
                SettingsPicker("settings.previewFontSize", selection: previewFontSizeSelection,
                               choices: QuickPanelPreviewFontSize.options) {
                    L10n.tr("settings.previewFontSize.points", $0)
                }
            }

            SettingsGroup(L10n.tr("settings.behavior")) {
                Toggle(L10n.tr("settings.autoPaste"), isOn: $quickPanelAutoPaste)
                Toggle(isOn: $singleClickPaste) {
                    SettingsLabel("settings.singleClickPaste", "settings.singleClickPaste.hint")
                }
                Toggle(L10n.tr("settings.addNewLine"), isOn: $addNewLineAfterPaste)
                Toggle(L10n.tr("settings.quickPanelLaunchAnimation"), isOn: $quickPanelLaunchAnimationEnabled)
                Toggle(L10n.tr("settings.quickPanelRememberFilter"), isOn: $quickPanelRememberLastFilter)
            }

            SettingsGroup {
                Button { showTabs.toggle() } label: {
                    HStack {
                        Text(L10n.tr("settings.quickPanelTabTypes"))
                        Spacer()
                        Image(systemName: showTabs ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if showTabs {
                    ForEach(QuickPanelSettings.displayTabs(tabOrder)) { item in
                        if item == .pinned { pinnedTabRow } else { tabItemRow(item) }
                    }
                }
            } header: {
                HStack {
                    Text(L10n.tr("settings.tabs"))
                    Spacer()
                    if tabOrder.map(\.storageID) != QuickPanelSettings.defaultTabOrderIDs {
                        Button(L10n.tr("settings.quickPanelTabTypes.reset")) {
                            tabOrder = QuickPanelSettings.resolvedTabItems(from: "")
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    }
                }
            } footer: {
                if showTabs { Text(L10n.tr("settings.quickPanelTabTypes.hint")) }
            }
        }
        .onAppear {
            ensureSpecifiedScreenSelection()
            tabOrder = QuickPanelSettings.resolvedTabItems(from: quickPanelTabOrder)
        }
        // 落盘挂在顺序变化上，不挂 performDrop：松手位置只要没落在某一行上
        // （行间缝隙、Section 边距），那个回调就不触发，顺序会只改了内存没进 defaults。
        .onChange(of: tabOrder) { _, newValue in
            let encoded = newValue.map(\.storageID).joined(separator: ",")
            if encoded != quickPanelTabOrder { quickPanelTabOrder = encoded }
        }
        .onChange(of: quickPanelPositionMode) {
            ensureSpecifiedScreenSelection()
        }
        .onChange(of: quickPanelScreenTarget) {
            ensureSpecifiedScreenSelection()
        }
    }

    private func ensureSpecifiedScreenSelection() {
        guard currentScreenTarget == .specified else { return }
        guard ScreenLocator.screen(for: quickPanelSpecifiedScreenID) == nil else { return }
        quickPanelSpecifiedScreenID = screenOptions.first?.id ?? ""
    }

    private var currentPositionTitle: String {
        switch currentPositionMode {
        case .remembered:
            return L10n.tr(QuickPanelPositionMode.remembered.titleKey)
        case .cursor:
            return L10n.tr(QuickPanelPositionMode.cursor.titleKey)
        case .menuBarIcon:
            return L10n.tr(QuickPanelPositionMode.menuBarIcon.titleKey)
        case .windowCenter:
            return L10n.tr(QuickPanelPositionMode.windowCenter.titleKey)
        case .screenCenter:
            switch currentScreenTarget {
            case .active:
                return L10n.tr(QuickPanelPositionMode.screenCenter.titleKey)
            case .specified:
                let screenName = screenOptions.first(where: { $0.id == quickPanelSpecifiedScreenID })?.name
                    ?? L10n.tr("settings.quickPanelSpecifiedScreen")
                return "\(L10n.tr(QuickPanelPositionMode.screenCenter.titleKey)) (\(screenName))"
            }
        }
    }

    /// 存的是「隐藏集合」而不是「显示集合」：这样新增内容类型时默认可见，
    /// 老用户的配置不会把它挡在外面（同 typeOrder 里 missing 自动追加的取舍）。
    /// 不用 `Label`：SF Symbols 宽窄不一（`</>` 比 `pin` 宽一截），Label 不钉图标宽度，
    /// 一列下来文字左边缘参差。自己给图标一个固定宽度再排文字。
    private func tabItemLabel(_ item: QuickPanelTabItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: item.icon)
                .frame(width: 18, alignment: .center)
                .foregroundStyle(.secondary)
            Text(item.label)
        }
    }

    private var pinnedTabRow: some View {
        HStack(spacing: 10) {
            // 占住和可拖行同宽的位置，标题才对得齐
            Color.clear.frame(width: 14, height: 1)
            tabItemLabel(.pinned)
            Spacer(minLength: 0)
            Toggle("", isOn: Self.tabVisibility(.pinned, storage: $quickPanelHiddenTabTypes))
                .accessibilityLabel(QuickPanelTabItem.pinned.label)
                .toggleStyle(SettingsSwitch(compact: true))
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private func tabItemRow(_ item: QuickPanelTabItem) -> some View {
        HStack(spacing: 10) {
            // 把手只是提示「这行能拖」，整行都是拖拽源——只让 6pt 宽的图标可拖太难点中
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.tertiary)
                .frame(width: 14)
            tabItemLabel(item)
            Spacer(minLength: 0)
            Toggle("", isOn: Self.tabVisibility(item, storage: $quickPanelHiddenTabTypes))
                .accessibilityLabel(item.label)
                .toggleStyle(SettingsSwitch(compact: true))
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onDrag {
            draggingTab = item
            return NSItemProvider(object: item.storageID as NSString)
        }
        .onDrop(of: [.text], delegate: TabItemDropDelegate(
            target: item,
            dragging: $draggingTab,
            items: $tabOrder
        ))
        .pointerCursor()
    }

    /// 存的是「隐藏集合」而不是「显示集合」：这样新增分类时默认可见，
    /// 老用户的配置不会把它挡在外面（同 typeOrder 里 missing 自动追加的取舍）。
    static func tabVisibility(_ item: QuickPanelTabItem, storage: Binding<String>) -> Binding<Bool> {
        Binding(
            get: {
                !QuickPanelSettings.hiddenTabIDs(from: storage.wrappedValue).contains(item.storageID)
            },
            set: { visible in
                var hidden = QuickPanelSettings.hiddenTabIDs(from: storage.wrappedValue)
                if visible {
                    hidden.remove(item.storageID)
                } else {
                    hidden.insert(item.storageID)
                }
                // 置顶不参与拖动排序，但和其他分类一样可以隐藏。
                storage.wrappedValue = ([QuickPanelSettings.pinnedTabID] + QuickPanelSettings.defaultTabOrderIDs)
                    .filter { hidden.contains($0) }
                    .joined(separator: ",")
            }
        )
    }

    @ViewBuilder
    private func positionMenuItem(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isSelected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func selectQuickPanelPosition(
        _ mode: QuickPanelPositionMode,
        screenTarget: QuickPanelScreenTarget = .active,
        screenID: String? = nil
    ) {
        quickPanelPositionMode = mode.rawValue

        if mode == .screenCenter {
            quickPanelScreenTarget = screenTarget.rawValue
            if screenTarget == .specified {
                quickPanelSpecifiedScreenID = screenID ?? screenOptions.first?.id ?? ""
            }
        }
    }
}

/// 拖拽重排：只动内存里的顺序，落盘交给外层对 `items` 的 onChange——
/// 松手不一定落在某一行上，`performDrop` 未必会触发。
private struct TabItemDropDelegate: DropDelegate {
    let target: QuickPanelTabItem
    @Binding var dragging: QuickPanelTabItem?
    @Binding var items: [QuickPanelTabItem]

    func dropEntered(info: DropInfo) {
        guard let source = dragging, source != target,
              let from = items.firstIndex(of: source),
              let to = items.firstIndex(of: target)
        else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            items.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func validateDrop(info: DropInfo) -> Bool { dragging != nil }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

// MARK: - Preview Pane

struct PreviewPane: View {
    @AppStorage("showLinkURL") private var showLinkURL = false
    @AppStorage("webPreviewEnabled") private var webPreviewEnabled = true
    @AppStorage("imageLinkPreviewEnabled") private var imageLinkPreviewEnabled = true
    @AppStorage("previewExecutesJavaScript") private var previewExecutesJavaScript = true
    @AppStorage("richTextPreviewEnabled") private var richTextPreviewEnabled = true
    @AppStorage("offlineModeEnabled") private var offlineModeEnabled = false

    var body: some View {
        SettingsPage {
            SettingsGroup {
                Toggle(L10n.tr("settings.showLinkURL"), isOn: $showLinkURL)
                Toggle(L10n.tr("settings.webPreview"), isOn: $webPreviewEnabled)
                // 「预览时执行网页脚本」依赖「网页预览」开启,两者有联动,紧挨着放。
                Toggle(L10n.tr("settings.previewExecutesJavaScript"), isOn: $previewExecutesJavaScript)
                    .disabled(!webPreviewEnabled || offlineModeEnabled)
                Toggle(L10n.tr("settings.imageLinkPreview"), isOn: $imageLinkPreviewEnabled)
                Toggle(L10n.tr("settings.richTextPreview"), isOn: $richTextPreviewEnabled)
            } header: {
                Text(L10n.tr("settings.linkPreview"))
            } footer: {
                Text(L10n.tr(offlineModeEnabled ? "settings.linkPreview.footer.offline" : "settings.linkPreview.footer"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .disabled(offlineModeEnabled)

            OCRSection()

            SMSCodeSection()
        }
    }
}

/// 「存储空间」页的自动清理：保留时长。
struct HistorySection: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var storage: StorageModel
    @AppStorage("retentionDays") private var retentionDays = 90
    @State private var pendingRetentionOldDays = 0
    @State private var pendingExpiredCount = 0
    @State private var showRetentionCleanConfirm = false

    private let allRetentionOptions = [1, 3, 7, 14, 30, 60, 90, 180, 365]

    var body: some View {
        SettingsGroup(L10n.tr("storage.autoClean")) {
            SettingsPicker("settings.retentionDays", selection: $retentionDays,
                           choices: [0] + allRetentionOptions) { days in
                days == 0 ? L10n.tr("settings.retentionDays.forever") : L10n.tr("settings.retentionDays.days", days)
            }
            .onChange(of: retentionDays) { oldValue, newValue in
                prepareRetentionCleanup(oldDays: oldValue, newDays: newValue)
            }
        }
        .alert(
            L10n.tr("settings.retentionDays.cleanConfirm", pendingExpiredCount),
            isPresented: $showRetentionCleanConfirm
        ) {
            Button(L10n.tr("action.delete"), role: .destructive) {
                // Defer deletion to next run loop iteration — the alert sheet close
                // animation triggers a layout pass that would access zombie SwiftData objects
                DispatchQueue.main.async {
                    executeRetentionCleanup()
                }
            }
            Button(L10n.tr("action.cancel"), role: .cancel) {
                retentionDays = pendingRetentionOldDays
            }
        } message: {
            Text(L10n.tr("settings.retentionDays.cleanWarning"))
        }
    }

    private func prepareRetentionCleanup(oldDays: Int, newDays: Int) {
        guard newDays > 0, (oldDays == 0 || newDays < oldDays) else { return }

        let cutoff = Calendar.current.date(byAdding: .day, value: -newDays, to: Date())!
        let descriptor = FetchDescriptor<ClipItem>()
        guard let allItems = try? modelContext.fetch(descriptor) else { return }
        let preservedGroupNames = SmartGroupRetention.preservedGroupNames(in: modelContext)
        let count = allItems.filter {
            $0.createdAt < cutoff
                && !$0.isPinned
                && !SmartGroupRetention.shouldPreserve(item: $0, preservedGroupNames: preservedGroupNames)
        }.count
        guard count > 0 else { return }

        pendingRetentionOldDays = oldDays
        pendingExpiredCount = count
        showRetentionCleanConfirm = true
    }

    private func executeRetentionCleanup() {
        let cutoff = Calendar.current.date(byAdding: .day, value: -retentionDays, to: Date())!
        let descriptor = FetchDescriptor<ClipItem>()
        guard let allItems = try? modelContext.fetch(descriptor) else { return }
        let preservedGroupNames = SmartGroupRetention.preservedGroupNames(in: modelContext)
        let expiredItems = allItems.filter {
            $0.createdAt < cutoff
                && !$0.isPinned
                && !SmartGroupRetention.shouldPreserve(item: $0, preservedGroupNames: preservedGroupNames)
        }
        guard !expiredItems.isEmpty else { return }
        // Through StorageCleaner so cached originals and freed database pages go too, and the
        // page's totals reflect it. Group counts are recalculated by the delete itself.
        Task {
            await StorageCleaner.delete(expiredItems, in: modelContext)
            await storage.refresh()
        }
    }
}

struct OCRSection: View {
    @AppStorage(OCRTaskCoordinator.enableOCRKey) private var ocrEnabled = false
    @AppStorage(OCRTaskCoordinator.autoOCRKey) private var autoProcess = true
    @AppStorage(OCRTaskCoordinator.markdownKey) private var ocrMarkdown = true
    @ObservedObject private var coordinator = OCRTaskCoordinator.shared

    var body: some View {
        SettingsGroup(L10n.tr("settings.ocr")) {
            Toggle(isOn: $ocrEnabled) {
                SettingsLabel("settings.ocr.enable", "settings.ocr.hint")
            }

            // Layout-aware Markdown OCR relies on RecognizeDocumentsRequest,
            // which only exists on macOS 26+. Hide the control on older
            // systems where it has no effect (the engine uses plain text).
            // Kept outside `if ocrEnabled`: it also governs the on-demand
            // "Paste OCR Text" path, which works with background OCR off.
            if #available(macOS 26.0, *) {
                Toggle(isOn: $ocrMarkdown) {
                    SettingsLabel("settings.ocr.markdown", "settings.ocr.markdown.hint")
                }
            }

            if ocrEnabled {
                // 启用后给一句内存提示：OCR 后台跑 Vision 会增加内存占用。
                Text(L10n.tr("settings.ocr.memoryHint"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle(L10n.tr("settings.ocr.auto"), isOn: $autoProcess)

                if coordinator.isScanning {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: Double(coordinator.scanCompleted), total: Double(max(coordinator.scanTotal, 1)))
                        HStack {
                            Text("\(coordinator.scanCompleted) / \(coordinator.scanTotal)")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.tr("settings.ocr.stopScan")) {
                                OCRTaskCoordinator.shared.cancelScan()
                            }
                            .pointerCursor()
                        }
                    }
                } else {
                    Button(L10n.tr("settings.ocr.scanExisting")) {
                        OCRTaskCoordinator.shared.scanExistingImages()
                    }
                    .pointerCursor()
                }
            }
        }
    }
}

// MARK: - Privacy Tab

struct PrivacyTab: View {
    @AppStorage("sensitiveDetectionEnabled") private var isSensitiveDetectionEnabled = true
    @AppStorage(UsageTracker.ANALYTICS_ENABLED_KEY) private var analyticsEnabled = true
    @AppStorage("offlineModeEnabled") private var offlineModeEnabled = false

    var body: some View {
        SettingsPage {
            SettingsGroup {
                Toggle(isOn: $offlineModeEnabled) {
                    SettingsLabel("settings.privacy.offlineMode", "settings.privacy.offlineMode.hint")
                }
            }

            SettingsGroup(L10n.tr("settings.privacy.sensitive")) {
                Toggle(isOn: $isSensitiveDetectionEnabled) {
                    SettingsLabel("settings.privacy.sensitiveDetection", "settings.privacy.sensitiveHint")
                }
                SensitiveRetentionRow()
            }

            IgnoredAppsSection()

            SettingsGroup(L10n.tr("settings.privacy.analytics")) {
                Toggle(isOn: $analyticsEnabled) {
                    SettingsLabel("settings.privacy.analyticsToggle", "settings.privacy.analyticsHint")
                }
                .disabled(offlineModeEnabled)
            }
        }
    }
}

/// How long sensitive clips are kept. Bound to a local copy, not `@AppStorage`: a
/// shorter limit is only written once the user confirms deleting what it expires —
/// the sweep runs as soon as the value lands.
private struct SensitiveRetentionRow: View {
    @Environment(\.modelContext) private var modelContext
    @State private var selection = SensitiveRetention.minutes
    @State private var pendingMinutes: Int?
    @State private var pendingCount = 0

    var body: some View {
        SettingsPicker("settings.privacy.sensitiveRetention",
                       selection: Binding(get: { selection }, set: { choose($0) }),
                       choices: SensitiveRetention.OPTIONS, name: Self.label)
        .alert(
            L10n.tr("settings.privacy.sensitiveRetention.cleanConfirm", pendingCount),
            isPresented: Binding(get: { pendingMinutes != nil }, set: { if !$0 { pendingMinutes = nil } })
        ) {
            Button(L10n.tr("action.delete"), role: .destructive) {
                let minutes = pendingMinutes
                pendingMinutes = nil
                // After the alert has closed — same reason as the history retention
                // cleanup: its close animation touches the rows being deleted.
                DispatchQueue.main.async { if let minutes { commit(minutes) } }
            }
            Button(L10n.tr("action.cancel"), role: .cancel) { pendingMinutes = nil }
        } message: {
            Text(L10n.tr("settings.retentionDays.cleanWarning"))
        }
        Text(L10n.tr("settings.privacy.sensitiveRetention.hint"))
            .font(.callout)
            .foregroundStyle(.secondary)
    }

    private func choose(_ minutes: Int) {
        if let cutoff = SensitiveRetention.cutoff(minutes: minutes) {
            let count = SensitiveRetention.expiredItems(in: modelContext, cutoff: cutoff).count
            if count > 0 {
                pendingCount = count
                pendingMinutes = minutes
                return
            }
        }
        commit(minutes)
    }

    private func commit(_ minutes: Int) {
        selection = minutes
        UserDefaults.standard.set(minutes, forKey: SensitiveRetention.MINUTES_KEY)
        ClipboardManager.shared.updateSensitiveSweep()
        ClipboardManager.shared.sweepSensitiveNow()
    }

    private static func label(_ minutes: Int) -> String {
        switch minutes {
        case 0: return L10n.tr("settings.privacy.sensitiveRetention.followHistory")
        case ..<60: return L10n.tr("settings.privacy.sensitiveRetention.minutes", minutes)
        case ..<1440: return L10n.tr("settings.privacy.sensitiveRetention.hours", minutes / 60)
        default: return L10n.tr("settings.retentionDays.days", minutes / 1440)
        }
    }
}

// MARK: - Automation Tab

struct AutomationTab: View {
    @AppStorage("automationEnabled") private var automationEnabled = true
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \AutomationRule.sortOrder) private var rules: [AutomationRule]
    private var enabledCount: Int { rules.filter(\.enabled).count }

    var body: some View {
        SettingsPage {
            automationContent
        }
    }

    private var automationContent: some View {
        Group {
            SettingsGroup {
                Toggle(L10n.tr("settings.automation.enabled"), isOn: $automationEnabled)
            }

            SettingsGroup {
                ForEach(rules) { rule in
                    Toggle(isOn: Binding(
                        get: { rule.enabled },
                        set: { rule.enabled = $0; try? modelContext.save() }
                    )) {
                        HStack {
                            Text(rule.isBuiltIn ? L10n.tr(rule.name) : rule.name)
                            Spacer()
                            Text(rule.triggerMode == .automatic
                                ? L10n.tr("settings.automation.auto")
                                : L10n.tr("settings.automation.manual"))
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                Button(L10n.tr("settings.automation.manage")) {
                    AutomationManagerWindow.show()
                }
                .pointerCursor()
            } header: {
                Text(L10n.tr("settings.automation.ruleCount", rules.count, enabledCount))
            } footer: {
                Text(L10n.tr("settings.automation.hint"))
            }
        }
    }

}

// MARK: - Support and About

struct SponsorTab: View {
    var body: some View {
        SettingsPage {
            SettingsIntro(title: L10n.tr("sponsor.title"), subtitle: L10n.tr("sponsor.desc"), support: true)
            SettingsGroup {
                SettingsLinkRow(key: "sponsor.donate", url: URL(string: "https://www.lifedever.com")!)
                SettingsLinkRow(key: "sponsor.star", url: URL(string: "https://github.com/lifedever/PasteMemo-app")!)
                SettingsLinkRow(key: "sponsor.feedback", url: URL(string: "https://github.com/lifedever/PasteMemo-app/issues")!)
            }
        }
    }
}

struct AboutTab: View {
    @EnvironmentObject private var nav: SettingsNavigationModel

    var body: some View {
        SettingsPage {
            SettingsIntro(subtitle: L10n.tr("about.description"))
            SettingsGroup {
                HStack {
                    Text(L10n.tr("settings.currentVersion"))
                    Spacer()
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "—")
                        .foregroundStyle(.secondary)
                }
                Button { nav.select(.update) } label: {
                    HStack {
                        Text(L10n.tr("settings.update"))
                        Spacer()
                        Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                HStack {
                    Text(L10n.tr("about.license"))
                    Spacer()
                    Text("GPL-3.0").foregroundStyle(.secondary)
                }
            }
            SettingsGroup {
                SettingsLinkRow(key: "about.website", url: URL(string: "https://www.lifedever.com/PasteMemo/")!)
                SettingsLinkRow(key: "about.help", url: URL(string: "https://www.lifedever.com/PasteMemo/help/")!)
                SettingsLinkRow(key: "menu.reportIssue", url: URL(string: "https://github.com/lifedever/PasteMemo-app/issues")!)
                SettingsLinkRow(key: "about.sourceCode", url: URL(string: "https://github.com/lifedever/PasteMemo-app")!)
            }
            Text("© 2026 lifedever.")
                .foregroundStyle(.secondary)
                .font(.system(size: 12))
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }
}
