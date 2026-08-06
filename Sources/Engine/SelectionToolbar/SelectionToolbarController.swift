import AppKit
import SwiftUI
import SwiftData

/// The selection floating toolbar: hotkey → grab the selected text in the
/// frontmost app (`SelectionGrabber`) → show a non-activating button strip
/// near the mouse. Owns the panel lifecycle, dismiss monitors, and every
/// button action. The panel never becomes key, so the target app keeps both
/// its focus ring and its selection the whole time.
@MainActor
@Observable
final class SelectionToolbarController: NSObject {
    static let shared = SelectionToolbarController()

    static let enabledKey = "selectionToolbarEnabled"
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    enum TranslationState {
        case idle
        case translating
        case translated(String)
        case failed(String)
    }

    /// Non-nil while the toolbar is shown; carries the grabbed text and the
    /// source app (used for history attribution and rule matching).
    private(set) var grab: SelectionGrabber.GrabResult?
    private(set) var translation: TranslationState = .idle

    private var panel: SelectionToolbarPanel?
    private var isGrabbing = false
    private var clickOutsideMonitor: Any?
    private var localKeyMonitor: Any?
    private var globalKeyMonitor: Any?

    private override init() {}

    // MARK: - Trigger / dismiss

    /// Hotkey entry point. Re-triggering while shown dismisses and grabs fresh.
    func trigger() {
        guard Self.isEnabled else { return }
        guard !isGrabbing else { return }
        if panel?.isVisible == true { dismiss() }

        isGrabbing = true
        Task { @MainActor in
            let result = await SelectionGrabber.grabSelectedText()
            isGrabbing = false
            switch result {
            case .success(let grabResult):
                grab = grabResult
                translation = .idle
                showPanel()
            case .failure(.noAccessibilityPermission):
                ToastCenter.shared.show(ToastDescriptor(
                    message: L10n.tr("selectionToolbar.toast.needAccessibility"), icon: .info))
                ClipboardManager.shared.requestAccessibilityPermission()
            case .failure:
                ToastCenter.shared.show(ToastDescriptor(
                    message: L10n.tr("selectionToolbar.toast.noSelection"), icon: .info))
            }
        }
    }

    func dismiss() {
        removeDismissMonitors()
        panel?.orderOut(nil)
        panel?.contentView = nil
        grab = nil
        translation = .idle
        if #available(macOS 15.0, *) {
            AppleTranslationCoordinator.shared.cancelPending()
        }
    }

    // MARK: - Actions

    func performTranslate() {
        guard #available(macOS 15.0, *), let grab else { return }
        if case .translating = translation { return }
        translation = .translating
        refreshPanelSize()
        let text = grab.text
        let targetID = TranslationSettings.resolvedTargetIdentifier
        Task { @MainActor in
            do {
                let result = try await AppleTranslationCoordinator.shared.translate(
                    text: text,
                    itemID: "selection-\(text.hashValue)",
                    target: Locale.Language(identifier: targetID)
                )
                guard case .translating = translation else { return }   // dismissed meanwhile
                translation = .translated(result)
                writeMarkedString(result)
                ToastCenter.shared.show(ToastDescriptor(
                    message: L10n.tr("selectionToolbar.toast.translationCopied"), icon: .success))
            } catch {
                guard case .translating = translation else { return }
                translation = .failed(error.localizedDescription)
            }
            refreshPanelSize()
        }
    }

    func performCopy() {
        guard let grab else { return }
        // No PasteMemo marker on purpose: the monitor should capture this as a
        // normal history entry, exactly as if the user had pressed ⌘C — source
        // attribution still points at the (still frontmost) target app.
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(grab.text, forType: .string)
        dismiss()
        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
    }

    func performSave() {
        guard let grab else { return }
        ClipboardManager.shared.insertText(
            grab.text,
            sourceApp: grab.appName,
            sourceAppBundleID: grab.appBundleID
        )
        dismiss()
        ToastCenter.shared.show(ToastDescriptor(
            message: L10n.tr("selectionToolbar.toast.saved"), icon: .success))
    }

    func performAppendToRelay() {
        guard let grab else { return }
        RelayManager.shared.addToQueue(texts: [grab.text])   // shows its own toast
        dismiss()
    }

    // MARK: - Automation menu

    func showAutomationMenu() {
        guard let grab, let contentView = panel?.contentView else { return }
        let rules = matchingManualRules(for: grab)
        let menu = NSMenu()
        if rules.isEmpty {
            let empty = NSMenuItem(
                title: L10n.tr("selectionToolbar.automation.empty"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        }
        for rule in rules {
            let title = rule.isBuiltIn ? L10n.tr(rule.name) : rule.name
            let item = NSMenuItem(title: title, action: #selector(runRuleMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = rule.ruleID
            menu.addItem(item)
        }
        let screenPoint = NSEvent.mouseLocation
        let windowPoint = contentView.window?.convertPoint(fromScreen: screenPoint) ?? .zero
        let viewPoint = contentView.convert(windowPoint, from: nil)
        menu.popUp(positioning: nil, at: viewPoint, in: contentView)
    }

    /// Enabled manual-trigger rules matching the grabbed text, capped at 5
    /// (same shape as the ⌘K palette's `manualRulesForPalette`). Metadata-only
    /// rules (assign group / pin / …) are dropped — meaningless for detached
    /// text that isn't a ClipItem.
    private func matchingManualRules(for grab: SelectionGrabber.GrabResult) -> [AutomationRule] {
        guard ProManager.AUTOMATION_ENABLED,
              let context = ClipboardManager.shared.modelContainer?.mainContext else { return [] }
        let descriptor = FetchDescriptor<AutomationRule>(
            predicate: #Predicate { $0.enabled },
            sortBy: [SortDescriptor(\.sortOrder)]
        )
        let enabled = (try? context.fetch(descriptor)) ?? []
        let filtered = enabled.filter { rule in
            guard rule.triggerMode == .manual else { return false }
            let textActions = rule.actions.filter { action in
                if case .runShortcut = action { return true }
                return !AutomationEngine.containsSpecialAction([action])
            }
            guard !textActions.isEmpty else { return false }
            if rule.conditions.isEmpty { return true }
            return AutomationEngine.matchesConditions(
                rule.conditions,
                logic: rule.conditionLogic,
                content: grab.text,
                contentType: .text,
                sourceApp: grab.appBundleID
            )
        }
        return Array(filtered.prefix(5))
    }

    @objc private func runRuleMenuItem(_ sender: NSMenuItem) {
        guard let ruleID = sender.representedObject as? String,
              let grab,
              let context = ClipboardManager.shared.modelContainer?.mainContext else { return }
        let descriptor = FetchDescriptor<AutomationRule>(
            predicate: #Predicate { $0.ruleID == ruleID }
        )
        guard let rule = try? context.fetch(descriptor).first else { return }
        runRule(rule, on: grab)
    }

    private func runRule(_ rule: AutomationRule, on grab: SelectionGrabber.GrabResult) {
        let shortcutAction = rule.actions.first { action in
            if case .runShortcut = action { return true }
            return false
        }
        if case .runShortcut(let name) = shortcutAction {
            // Shortcut output is async and possibly non-text: trigger only,
            // never paste back.
            let text = grab.text
            Task { @MainActor in
                _ = try? await ShortcutRunner.run(
                    name: name, content: text, imageData: nil, contentType: .text)
            }
            dismiss()
            ToastCenter.shared.show(ToastDescriptor(
                message: L10n.tr("selectionToolbar.toast.shortcutTriggered"), icon: .success))
            return
        }

        let result = AutomationEngine.apply(rule.actions, to: grab.text)
        // Replace the original selection: the toolbar never took focus, so the
        // target app still holds it — write the result and synthesize a bare ⌘V.
        // If the context turns out to be read-only the paste is a silent no-op
        // and the result simply stays on the clipboard as a fallback.
        writeMarkedString(result)
        ClipboardManager.shared.simulateCommandV(
            targetPid: NSWorkspace.shared.frontmostApplication?.processIdentifier)
        let title = rule.isBuiltIn ? L10n.tr(rule.name) : rule.name
        dismiss()
        ToastCenter.shared.show(ToastDescriptor(
            message: L10n.tr("selectionToolbar.toast.ruleApplied", title), icon: .success))
    }

    /// Write derived text to the pasteboard as a PasteMemo write (marker +
    /// baseline sync) so it never re-enters history. Safe without pausing the
    /// monitor: everything here is synchronous on the main thread, so the
    /// 500ms poll timer cannot interleave.
    private func writeMarkedString(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.markAsPasteMemoWrite()
        ClipboardManager.shared.lastChangeCount = pasteboard.changeCount
        if RelayManager.shared.isActive {
            RelayManager.shared.skipMonitorNextChange()
        }
    }

    // MARK: - Panel

    private func showPanel() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let host = FirstMouseHostingView(rootView: FloatingToolbarView(controller: self))
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        panel.setContentSize(host.fittingSize)
        positionAtCursor(panel)
        panel.orderFrontRegardless()
        installDismissMonitors()
    }

    private func makePanel() -> SelectionToolbarPanel {
        let panel = SelectionToolbarPanel(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 40),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        // .statusBar, not .floating: floating sits too close to normal windows
        // and gets covered by the frontmost app (issue #78).
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isExcludedFromWindowsMenu = true
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        return panel
    }

    /// IME-style four-quadrant placement next to the mouse (same logic as the
    /// quick panel's cursor mode), clamped to the screen.
    private func positionAtCursor(_ panel: NSPanel) {
        guard let screen = NSScreen.screenWithMouse ?? NSScreen.main else { return }
        let mouse = NSEvent.mouseLocation
        let visibleFrame = screen.visibleFrame
        let panelSize = panel.frame.size
        let gap: CGFloat = 8

        let spaceRight = visibleFrame.maxX - mouse.x
        let spaceLeft = mouse.x - visibleFrame.minX
        let placeRight = spaceRight >= panelSize.width + gap || spaceRight >= spaceLeft

        let spaceBelow = mouse.y - visibleFrame.minY
        let spaceAbove = visibleFrame.maxY - mouse.y
        let placeBelow = spaceBelow >= panelSize.height + gap || spaceBelow >= spaceAbove

        let origin = CGPoint(
            x: placeRight ? mouse.x + gap : mouse.x - gap - panelSize.width,
            y: placeBelow ? mouse.y - gap - panelSize.height : mouse.y + gap
        )
        panel.setFrameOrigin(clampedOrigin(origin, panelSize: panelSize, visibleFrame: visibleFrame))
    }

    /// Re-measure after the translation card appears/changes: keep the top
    /// edge anchored (grow downward), re-clamp to the screen.
    private func refreshPanelSize() {
        guard let panel, let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let newSize = host.fittingSize
        guard newSize != panel.frame.size else { return }
        let topY = panel.frame.maxY
        var origin = CGPoint(x: panel.frame.origin.x, y: topY - newSize.height)
        if let screen = panel.screen ?? NSScreen.screenWithMouse {
            origin = clampedOrigin(origin, panelSize: newSize, visibleFrame: screen.visibleFrame)
        }
        panel.setFrame(NSRect(origin: origin, size: newSize), display: true)
    }

    private func clampedOrigin(_ origin: CGPoint, panelSize: CGSize, visibleFrame: CGRect) -> CGPoint {
        let maxX = max(visibleFrame.minX, visibleFrame.maxX - panelSize.width)
        let maxY = max(visibleFrame.minY, visibleFrame.maxY - panelSize.height)
        return CGPoint(
            x: min(max(origin.x, visibleFrame.minX), maxX),
            y: min(max(origin.y, visibleFrame.minY), maxY)
        )
    }

    // MARK: - Dismiss monitors

    private func installDismissMonitors() {
        removeDismissMonitors()
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            guard let self, let panel = self.panel, panel.isVisible else { return }
            if panel.frame.contains(NSEvent.mouseLocation) { return }
            Task { @MainActor in self.dismiss() }
        }
        // Esc closes the toolbar. Local monitor covers clicks inside our own
        // windows; the global one covers the (usual) case where the target app
        // still owns the keyboard — it can't consume the event, which is fine.
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel?.isVisible == true, event.keyCode == 53 else { return event }
            self.dismiss()
            return nil
        }
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53 else { return }
            Task { @MainActor in self.dismiss() }
        }
    }

    private func removeDismissMonitors() {
        if let monitor = clickOutsideMonitor { NSEvent.removeMonitor(monitor); clickOutsideMonitor = nil }
        if let monitor = localKeyMonitor { NSEvent.removeMonitor(monitor); localKeyMonitor = nil }
        if let monitor = globalKeyMonitor { NSEvent.removeMonitor(monitor); globalKeyMonitor = nil }
    }
}

/// Never becomes key: the target app keeps keyboard focus and its selection,
/// and the macOS 26 `orderOut`-of-a-key-capable-panel stall (see
/// QuickPanelWindowController) can't occur.
private final class SelectionToolbarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
}

/// The panel is never key, so every click arrives as a "first mouse" — accept
/// it so SwiftUI buttons respond on the first click.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
