import AppKit
import SwiftData
import SwiftUI

/// 紧凑态永久可见的 Hero 分区：计数 + 规则 pill + 齿轮 / 当前内容 + 预览 diff /
/// 进度色块 / 上一条·跳过 / 循环·结束后自动退出 / 暂停·退出·清空退出 + 抽屉把手。
struct RelayHeroCard: View {
    @Environment(\.studioAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    private var activeInk: Color { accent.ink(dark: scheme == .dark) }
    @Bindable var manager: RelayManager
    let drawerOpen: Bool
    let onToggleDrawer: () -> Void
    @State private var showSettingsPopover = false
    @AppStorage("relayAutomationRuleId") private var settingAutomationRuleId = ""
    @AppStorage("relayPreviewEnabled") private var settingPreviewEnabled = false
    @AppStorage("relayLoopEnabled") private var settingLoopEnabled = false
    @Query(filter: #Predicate<AutomationRule> { $0.enabled == true })
    private var enabledRules: [AutomationRule]

    var body: some View {
        VStack(spacing: 0) {
            topBar
            VStack(spacing: 0) {
                progressBar
                currentContent
            }
            .padding(.top, 11)
            .background { RelayPaper() }
            .padding(.horizontal, 11)
            mainActions.padding(.top, 11)
            Divider().opacity(0.3)
            modeRow
            bottomBar
        }
    }

    // MARK: - Top bar (count + rule pill + settings)

    private var topBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.right.arrow.left")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(activeInk)
            Text(L10n.tr("relay.title"))
                .font(.system(size: 14, weight: .semibold))
                .lineLimit(1)
            Text(manager.progressText)
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(activeInk)
                .fixedSize()
            Spacer()
            if let rule = activeRule {
                rulePill(rule)
                Spacer()
            } else {
                Color.clear.frame(height: 16)
            }
            Button { showSettingsPopover.toggle() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 29, height: 29)
                    .modifier(GlassSurface(shape: Circle()))
            }
            .buttonStyle(StudioPress())
            .popover(isPresented: $showSettingsPopover, arrowEdge: .top) {
                RelaySettingsPopover()
                    .modifier(StudioTint())
                    .modelContainer(PasteMemoApp.sharedModelContainer)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(WindowDragArea())
    }

    private var activeRule: AutomationRule? {
        guard !settingAutomationRuleId.isEmpty else { return nil }
        return enabledRules.first { $0.ruleID == settingAutomationRuleId }
    }

    private func rulePill(_ rule: AutomationRule) -> some View {
        HStack(spacing: 4) {
            Menu {
                ForEach(enabledRules) { r in
                    Button {
                        settingAutomationRuleId = r.ruleID
                    } label: {
                        if r.ruleID == settingAutomationRuleId {
                            Label(ruleDisplayName(r), systemImage: "checkmark")
                        } else {
                            Text(ruleDisplayName(r))
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "bolt.fill").font(.system(size: 10))
                    Text(ruleDisplayName(rule)).font(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if settingPreviewEnabled {
                        Text("· " + L10n.tr("relay.settings.preview"))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .foregroundStyle(accent.color)
            }
            .menuStyle(.button)
            .buttonStyle(StudioPress())
            .menuIndicator(.hidden)
            .fixedSize()

            Button {
                settingAutomationRuleId = ""
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(StudioPress())
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(accent.color.opacity(0.15), in: Capsule())
        .help(L10n.tr("relay.banner.clickToClear"))
        .contextMenu {
            ForEach(enabledRules) { r in
                Button {
                    settingAutomationRuleId = r.ruleID
                } label: {
                    if r.ruleID == settingAutomationRuleId {
                        Label(ruleDisplayName(r), systemImage: "checkmark")
                    } else {
                        Text(ruleDisplayName(r))
                    }
                }
            }
        }
    }

    // MARK: - Current content

    @ViewBuilder private var currentContent: some View {
        if let item = manager.currentItem {
            VStack(alignment: .leading, spacing: 6) {
                sourceBadge(for: item)
                Text(item.isFile ? item.displayName : heroDisplayText(item.content))
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(3)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                if let preview = previewDiff(for: item) {
                    Text("→ " + preview)
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color.primary.opacity(0.05))
                        )
                        .overlay(
                            Rectangle()
                                .fill(Color.primary.opacity(0.2))
                                .frame(width: 2),
                            alignment: .leading
                        )
                        .lineLimit(3)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        } else {
            RelayEmptyState()
        }
    }

    @ViewBuilder private func sourceBadge(for item: RelayItem) -> some View {
        if let bundleID = item.sourceAppBundleID,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            HStack(spacing: 5) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 11, height: 11)
                Text(FileManager.default.displayName(atPath: url.path))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func heroDisplayText(_ s: String) -> String {
        let cap = 2_000
        return s.count <= cap ? s : String(s.prefix(cap)) + "…"
    }

    private func previewDiff(for item: RelayItem) -> String? {
        guard let rule = activeRule, settingPreviewEnabled, item.contentKind == .text else { return nil }
        guard item.content.utf8.count <= 64 * 1024 else { return nil }
        guard RelayRuleResolver.matches(rule, item: item) else { return nil }
        let processed = AutomationEngine.apply(rule.actions, to: item.content)
        return processed == item.content ? nil : processed
    }

    // MARK: - Progress bar (color blocks)

    @ViewBuilder private var progressBar: some View {
        if !manager.items.isEmpty {
            GeometryReader { geometry in
                // Keep the indicators within the card even for a nearly full queue.
                let gap = min(3, geometry.size.width / CGFloat(manager.items.count * 2))
                HStack(spacing: gap) {
                    ForEach(manager.items) { item in
                        Capsule().fill(color(for: item))
                            .help(item.isFile ? item.displayName : String(item.content.prefix(60)))
                    }
                }
            }
            .frame(height: 4)
            .padding(.horizontal, 14)
        }
    }

    private func color(for item: RelayItem) -> Color {
        switch item.state {
        case .done: return .green.opacity(0.5)
        case .current: return accent.color
        case .skipped: return .secondary.opacity(0.5)
        case .pending: return .secondary.opacity(0.15)
        }
    }

    // MARK: - Main actions (prev / skip)

    @ViewBuilder private var mainActions: some View {
        HStack(spacing: 8) {
            Button { manager.rollback() } label: {
                Label(L10n.tr("relay.previous"), systemImage: "chevron.left")
                    .font(.system(size: 11))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .modifier(GlassSurface(shape: Capsule()))
            }
            .buttonStyle(StudioPress())
            .disabled(manager.currentIndex == 0)
            .foregroundStyle(.secondary)

            Spacer()

            Button { manager.skip() } label: {
                HStack(spacing: 3) {
                    Text(L10n.tr("relay.skip"))
                    Image(systemName: "chevron.right")
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundStyle(activeInk)
                .modifier(GlassSurface(shape: Capsule()))
            }
            .buttonStyle(StudioPress())
            .disabled(manager.isQueueExhausted)

            Button {
                manager.pasteAll()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: manager.isPastingAll ? "stop.fill" : "play.fill")
                    Text(manager.isPastingAll ? L10n.tr("relay.pasteAll.stop") : L10n.tr("relay.pasteAll"))
                }
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundStyle(.white)
                .background((manager.isPastingAll ? Color.red : accent.color).gradient, in: Capsule())
            }
            .buttonStyle(StudioPress())
            .disabled(manager.isQueueExhausted && !manager.isPastingAll)
            .help(L10n.tr("relay.pasteAll.help"))
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 10)
    }

    // MARK: - Mode row

    private var modeRow: some View {
        HStack(spacing: 10) {
            Button {
                settingLoopEnabled.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 10))
                    Text(L10n.tr("relay.loop"))
                        .font(.system(size: 11))
                }
                .foregroundStyle(settingLoopEnabled ? accent.color : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    (settingLoopEnabled ? accent.color.opacity(0.15) : Color.primary.opacity(0.05)),
                    in: Capsule()
                )
            }
            .buttonStyle(StudioPress())
            .help(L10n.tr("relay.loop"))

            Toggle(isOn: $manager.autoExitOnEmpty) {
                Text(L10n.tr("relay.autoExit.short"))
                    .font(.system(size: 11))
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)

            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Bottom bar

    private var bottomBar: some View {
        HStack(spacing: 6) {
            pillButton(
                icon: manager.isPaused ? "play.fill" : "pause.fill",
                title: manager.isPaused ? L10n.tr("relay.resume") : L10n.tr("relay.pause"),
                tint: manager.isPaused ? .green : .secondary
            ) {
                if manager.isPaused { manager.resume() } else { manager.pause() }
            }

            pillButton(icon: "rectangle.portrait.and.arrow.right", title: L10n.tr("relay.exit"), tint: .secondary) {
                manager.deactivate()
            }

            pillButton(icon: "trash", title: L10n.tr("relay.clearAndExit"), tint: .red) {
                manager.deactivate(clearQueue: true)
            }
            .disabled(manager.items.isEmpty)

            Spacer()

            Button {
                onToggleDrawer()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: drawerOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10))
                    Text(drawerOpen ? L10n.tr("relay.collapse") : L10n.tr("relay.expand"))
                        .font(.system(size: 11))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .buttonStyle(StudioPress())
            .help(drawerOpen ? L10n.tr("relay.collapse") : L10n.tr("relay.expand"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func pillButton(icon: String, title: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: icon).font(.system(size: 9))
                Text(title).font(.system(size: 11))
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.1), in: Capsule())
        }
        .buttonStyle(StudioPress())
    }

    private func ruleDisplayName(_ rule: AutomationRule) -> String {
        let translated = L10n.tr(rule.name)
        return translated == rule.name && rule.name.hasPrefix("automation.") ? rule.name : translated
    }
}


/// Static card decoration. Queue state and drawer size remain owned by the
/// existing relay manager and floating window.
private struct RelayPaper: View {
    @Environment(\.studioAccent) private var accent
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let paper = accent.paper
        let card = RoundedRectangle(cornerRadius: 15)
        card.fill(LinearGradient(colors: [.pm(dark ? paper.dark : paper.light),
                                          .pm(dark ? paper.darkEnd : paper.lightEnd)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay {
                Canvas { context, size in
                    var dots = Path()
                    for x in stride(from: 5.0, to: size.width, by: 10) {
                        for y in stride(from: 5.0, to: size.height, by: 10) {
                            dots.addEllipse(in: CGRect(x: x, y: y, width: 1.3, height: 1.3))
                        }
                    }
                    context.fill(dots, with: .color(Color.pm(dark ? paper.top : paper.speck).opacity(0.22)))
                }
                .mask(LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing))
                .clipShape(card)
            }
            .overlay(card.strokeBorder(accent.color.opacity(0.15), lineWidth: 0.7))
            .allowsHitTesting(false)
    }
}
