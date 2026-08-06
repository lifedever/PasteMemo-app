import SwiftUI

/// Settings → 悬浮工具栏: the selection toolbar's own section (enable toggle +
/// hotkey recorder) plus the translation section, which lives here because the
/// toolbar is translation's entry point.
struct SelectionToolbarPane: View {
    @AppStorage(SelectionToolbarController.enabledKey) private var toolbarEnabled = true
    @AppStorage("selectionToolbarHotkeyKeyCode") private var toolbarKeyCode = -1
    @AppStorage("selectionToolbarHotkeyModifiers") private var toolbarModifiers = -1
    @ObservedObject private var hotkeyManager = HotkeyManager.shared

    var body: some View {
        Form {
            Section {
                Toggle(L10n.tr("selectionToolbar.enable"), isOn: $toolbarEnabled)
                    .onChange(of: toolbarEnabled) {
                        hotkeyManager.updateSelectionToolbarEnabled()
                    }

                HStack {
                    Text(L10n.tr("selectionToolbar.shortcut"))
                    Spacer()
                    if hotkeyManager.isSelectionToolbarCleared {
                        Text(L10n.tr("settings.shortcut.none"))
                            .foregroundStyle(.tertiary)
                            .font(.callout)
                    }
                    ShortcutRecorder(
                        keyCode: $toolbarKeyCode,
                        modifiers: $toolbarModifiers,
                        onChanged: applyToolbarShortcut
                    )
                    .frame(width: 140, height: 24)
                    Button {
                        hotkeyManager.clearSelectionToolbarShortcut()
                        toolbarKeyCode = -1
                        toolbarModifiers = -1
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .pointerCursor()
                }
                .disabled(!toolbarEnabled)
            } header: {
                Text(L10n.tr("settings.selectionToolbar"))
            } footer: {
                Text(L10n.tr("selectionToolbar.description"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if #available(macOS 15.0, *) {
                TranslationSettingsSection()
            }
        }
        .formStyle(.grouped)
    }

    private func applyToolbarShortcut() {
        HotkeyManager.shared.updateSelectionToolbarShortcut(
            keyCode: toolbarKeyCode,
            modifiers: toolbarModifiers
        )
    }
}
