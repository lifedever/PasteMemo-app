import AppKit
import Carbon.HIToolbox

/// Grabs the text currently selected in the frontmost app by synthesizing ⌘C,
/// then restores the user's pasteboard — the selection toolbar's only data
/// source. Because PasteMemo is itself the clipboard manager, the whole
/// round-trip can be hidden from history: the monitor is paused for the
/// (<300ms) grab window and the restore write carries the PasteMemo marker.
@MainActor
enum SelectionGrabber {
    enum GrabError: Error {
        case noAccessibilityPermission
        case noSelection   // timeout: the app never wrote the pasteboard (nothing selected)
        case emptyText     // pasteboard changed but carried no usable string
    }

    struct GrabResult {
        let text: String
        let appName: String?
        let appBundleID: String?
    }

    /// One poll tick while waiting for the target app to service the ⌘C.
    private static let POLL_INTERVAL: Duration = .milliseconds(10)
    /// Give up after 30 ticks (~300ms). Slow responders (some Electron apps)
    /// may miss this window and read as "no selection" — deliberately not
    /// raised, because the whole budget is popup latency the user feels.
    private static let MAX_POLLS = 30

    static func grabSelectedText() async -> Result<GrabResult, GrabError> {
        guard AXIsProcessTrusted() else { return .failure(.noAccessibilityPermission) }
        guard let frontApp = NSWorkspace.shared.frontmostApplication else {
            return .failure(.noSelection)
        }

        let pasteboard = NSPasteboard.general
        // Plain-string fallback for when the full snapshot can't be captured
        // (over MAX_SNAPSHOT_BYTES): restoring just the text beats leaving the
        // grabbed selection on the user's clipboard.
        let originalString = pasteboard.string(forType: .string)
        let snapshot = ClipboardManager.shared.capturePasteboardSnapshot(from: pasteboard)
        let baseline = pasteboard.changeCount

        // Stop the 500ms poller for the whole grab window so the transient
        // ⌘C write can never be captured into history.
        ClipboardManager.shared.pauseMonitoring(persistent: false)

        simulateCommandC(toPid: frontApp.processIdentifier)

        var text: String?
        for _ in 0..<MAX_POLLS {
            try? await Task.sleep(for: POLL_INTERVAL)
            if pasteboard.changeCount != baseline {
                text = pasteboard.string(forType: .string)
                break
            }
        }

        let pasteboardChanged = pasteboard.changeCount != baseline
        if pasteboardChanged {
            if let snapshot {
                ClipboardManager.shared.restorePasteboardSnapshot(snapshot, to: pasteboard)
            } else {
                pasteboard.clearContents()
                if let originalString {
                    pasteboard.setString(originalString, forType: .string)
                }
            }
            pasteboard.markAsPasteMemoWrite()
        }
        // resume → startMonitoring re-baselines lastChangeCount itself, so the
        // restore write above is invisible to the main monitor.
        ClipboardManager.shared.resumeMonitoring(persistent: false)
        if RelayManager.shared.isActive {
            RelayManager.shared.skipMonitorNextChange()
        }

        guard pasteboardChanged else { return .failure(.noSelection) }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure(.emptyText)
        }
        let isSelf = (frontApp.bundleIdentifier ?? "").contains("pastememo")
        return .success(GrabResult(
            text: text,
            appName: isSelf ? nil : frontApp.localizedName,
            appBundleID: frontApp.bundleIdentifier
        ))
    }

    /// Mirror of `ClipboardManager.simulateCommandV` (see the comments there for
    /// the privateState / four-event / DEVICE_LCMD_FLAG rationale), with C
    /// resolved through the active keyboard layout.
    private static func simulateCommandC(toPid pid: pid_t) {
        let source = CGEventSource(stateID: .privateState)
        let cKeyCode = CGKeyCode(KeyboardLayout.virtualKey(for: "c") ?? UInt16(kVK_ANSI_C))
        let cmdKeyCode: CGKeyCode = 0x37
        guard let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: cmdKeyCode, keyDown: true),
              let cDown = CGEvent(keyboardEventSource: source, virtualKey: cKeyCode, keyDown: true),
              let cUp = CGEvent(keyboardEventSource: source, virtualKey: cKeyCode, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: cmdKeyCode, keyDown: false) else { return }
        let cmdFlags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | DEVICE_LCMD_FLAG)
        cmdDown.flags = cmdFlags
        cDown.flags = cmdFlags
        cUp.flags = cmdFlags
        cmdUp.flags = []
        for event in [cmdDown, cDown, cUp, cmdUp] {
            event.postToPid(pid)
        }
    }
}
