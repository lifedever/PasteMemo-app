import AppKit
import SwiftData
import SwiftUI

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
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var adding = false
    @State private var previewing = false
    @Query(filter: #Predicate<AutomationRule> { $0.enabled == true })
    private var enabledRules: [AutomationRule]

    var body: some View {
        VStack(spacing: 0) {
            topBar
            VStack(spacing: 10) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(manager.isPaused || manager.currentItem == nil ? Color.secondary : .green)
                        .frame(width: 6, height: 6)
                    Text(L10n.tr(statusKey)).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(manager.currentIndex) / \(manager.items.count)").monospacedDigit()
                        .contentTransition(.numericText())
                }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(activeInk)
                progressBar
                currentContent.frame(height: 42)
            }
            .padding(.horizontal, 13)
            .frame(height: 108)
            .animation(reduce ? nil : .easeOut(duration: 0.18), value: manager.currentItem?.id)
            .background { RelayPaper() }
            .padding(.horizontal, 11)
            mainActions.padding(.top, 12).padding(.bottom, 9)
        }
        .popover(isPresented: $adding) {
            RelayHistoryPicker(manager: manager)
                .modifier(StudioTint())
        }
    }

    private var statusKey: String {
        if manager.isPaused { return "relay.paused" }
        if manager.items.isEmpty { return "relay.emptyHint" }
        return manager.isQueueExhausted ? "studio.done" : "studio.next"
    }

    private var topBar: some View {
        HStack(spacing: 7) {
            Image(systemName: "arrow.right.arrow.left").foregroundStyle(activeInk)
            Text(L10n.tr("relay.title")).lineLimit(1)
            Spacer(minLength: 0)
            if let rule = activeRule { rulePill(rule) }
            StudioIcon(symbol: "slider.horizontal.3", title: L10n.tr("relay.settings.tooltip.default"),
                       active: activeRule != nil, size: 28) {
                showSettingsPopover.toggle()
            }
            .popover(isPresented: $showSettingsPopover, arrowEdge: .top) {
                VStack(spacing: 0) {
                    RelaySettingsPopover()
                    Divider()
                    HStack {
                        Button(L10n.tr("relay.previous")) { manager.rollback() }.disabled(manager.currentIndex == 0)
                        Button(L10n.tr("relay.reverse")) { manager.reverseItems() }
                        Button(L10n.tr("relay.clearAll"), role: .destructive) { manager.clearAll() }
                        Button(L10n.tr("relay.clearAndExit"), role: .destructive) { manager.deactivate(clearQueue: true) }
                    }
                    .disabled(manager.items.isEmpty)
                    .padding(12)
                }
                .modifier(StudioTint())
            }
            StudioIcon(symbol: drawerOpen ? "chevron.up" : "chevron.down",
                       title: L10n.tr(drawerOpen ? "studio.collapse" : "studio.expand"),
                       size: 28, action: onToggleDrawer)
                .disabled(manager.items.isEmpty)
            StudioIcon(symbol: "xmark", title: L10n.tr("relay.exitRelay"), size: 28) { manager.deactivate() }
        }
        .font(.system(size: 14, weight: .semibold))
        .padding(.leading, 16).padding(.trailing, 11)
        .frame(height: 48)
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
            Button { previewing = true } label: {
                HStack(spacing: 11) {
                    RelayThumbnail(item: item, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.studioTitle)
                            .font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(previewDiff(for: item).map { "→ " + $0 } ?? item.studioSubtitle)
                            .font(.system(size: 11.5)).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    StudioKey(text: shortcut).fixedSize()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(StudioPress())
            .popover(isPresented: $previewing) { RelayItemPreview(item: item) }
            .id(item.id)
            .transition(reduce ? .identity : .opacity.combined(with: .offset(y: 3)))
        } else {
            Button(action: primary) {
                HStack {
                    Image(systemName: manager.items.isEmpty ? "plus" : "arrow.counterclockwise")
                    Text(L10n.tr(primaryKey)).font(.system(size: 14, weight: .semibold))
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(StudioPress())
        }
    }

    private var shortcut: String {
        let handler = RelayHotkeyHandler()
        return shortcutDisplayString(keyCode: handler.pasteKeyCode, modifiers: handler.pasteModifiers)
    }

    private func previewDiff(for item: RelayItem) -> String? {
        guard let rule = activeRule, settingPreviewEnabled, item.contentKind == .text else { return nil }
        guard item.content.utf8.count <= 64 * 1024 else { return nil }
        guard RelayRuleResolver.matches(rule, item: item) else { return nil }
        let processed = AutomationEngine.apply(rule.actions, to: item.content)
        return processed == item.content ? nil : processed
    }

    // MARK: - Progress bar (color blocks)

    private var progressBar: some View {
        GeometryReader { geometry in
            let gap = min(4, geometry.size.width / CGFloat(max(1, manager.items.count * 2)))
            HStack(spacing: gap) {
                ForEach(manager.items) { item in
                    Capsule().fill(color(for: item))
                        .help(item.studioTitle)
                }
            }
        }
        .frame(height: 4)
        .animation(reduce ? nil : .easeOut(duration: 0.18), value: manager.currentIndex)
    }

    private func color(for item: RelayItem) -> Color {
        switch item.state {
        case .done: accent.color
        case .current: accent.color.opacity(0.56)
        case .skipped: .secondary.opacity(0.5)
        case .pending: .secondary.opacity(0.17)
        }
    }

    private var primaryKey: String {
        if manager.isPaused { return "relay.resume" }
        if manager.items.isEmpty { return "studio.add" }
        return manager.isQueueExhausted ? "studio.again" : "studio.pasteNext"
    }

    private func primary() {
        if manager.isPaused { manager.resume() }
        else if manager.items.isEmpty { adding = true }
        else if manager.isQueueExhausted { manager.restartQueue() }
        else { manager.pasteNext() }
    }

    private var mainActions: some View {
        HStack(spacing: 7) {
            StudioIcon(symbol: "plus", title: L10n.tr("studio.add")) { adding = true }
                .modifier(GlassSurface(shape: Circle()))
            StudioIcon(symbol: manager.isPaused ? "play" : "pause",
                       title: L10n.tr(manager.isPaused ? "relay.resume" : "relay.pause")) {
                if manager.isPaused { manager.resume() } else { manager.pause() }
            }
            .modifier(GlassSurface(shape: Circle()))
            Button { manager.skip() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "forward.end")
                    Text(L10n.tr("relay.skip"))
                }
                .foregroundStyle(scheme == .dark ? Color.white : .pm(0x25252b))
                .frame(width: 86, height: 32)
                .modifier(GlassSurface(shape: Capsule()))
            }
            .disabled(manager.isQueueExhausted)
            Button(action: primary) {
                Label(L10n.tr(primaryKey),
                      systemImage: manager.isPaused ? "play" : manager.items.isEmpty ? "plus" :
                        manager.isQueueExhausted ? "arrow.counterclockwise" : "return")
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32)
                    .foregroundStyle(.white)
                    .background(accent.color.gradient, in: Capsule())
            }
            .disabled(manager.isPastingAll)
        }
        .font(.system(size: 12.5, weight: .semibold))
        .lineLimit(1).minimumScaleFactor(0.78)
        .buttonStyle(StudioPress())
        .padding(.horizontal, 11)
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

private struct RelayHistoryPicker: View {
    let manager: RelayManager
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var store = ClipItemStore()
    @State private var choices: [PersistentIdentifier] = []

    var body: some View {
        VStack(spacing: 10) {
            Text(L10n.tr("relay.addToQueue")).font(.headline)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(store.items, id: \.persistentModelID) { clip in
                        let id = clip.persistentModelID
                        Button {
                            if let index = choices.firstIndex(of: id) { choices.remove(at: index) }
                            else { choices.append(id) }
                        } label: {
                            QuickClipRow(item: clip, isSelected: choices.contains(id), titleWeight: nil,
                                         pickNumber: choices.firstIndex(of: id).map { $0 + 1 })
                        }
                        .buttonStyle(StudioPress())
                        .onAppear { if store.items.last?.persistentModelID == id && store.hasMore { store.loadMore() } }
                    }
                }
            }
            .overlay { if store.items.isEmpty { Text(L10n.tr("relay.emptyHint")).foregroundStyle(.secondary) } }
            HStack {
                Button(L10n.tr("action.cancel")) { dismiss() }
                Spacer()
                Button(L10n.tr("studio.add")) {
                    let selected = choices.compactMap { id in
                        store.items.first { !$0.isGone && $0.persistentModelID == id }
                    }
                    manager.addToQueue(clipItems: selected)
                    dismiss()
                }.modifier(StudioAction(prominent: true)).disabled(choices.isEmpty)
            }
        }
        .padding(14).frame(width: 356, height: 380)
        .onAppear { store.isActive = true; store.configure(modelContext: context) }
        .onDisappear { store.isActive = false }
        .modifier(StudioEntrance(kind: .popup))
    }
}
