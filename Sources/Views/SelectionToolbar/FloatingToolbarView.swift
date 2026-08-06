import SwiftUI

/// Content of the selection floating toolbar: a horizontal strip of icon
/// buttons plus the translation result card. Lives in a panel that is never
/// key, so there are no text inputs here — buttons and static text only.
struct FloatingToolbarView: View {
    let controller: SelectionToolbarController

    private var relayManager: RelayManager { RelayManager.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 2) {
                if #available(macOS 15.0, *), TranslationSettings.isEnabled {
                    toolbarButton("translate", help: L10n.tr("cmd.translate")) {
                        controller.performTranslate()
                    }
                }
                toolbarButton("doc.on.doc", help: L10n.tr("action.copy")) {
                    controller.performCopy()
                }
                toolbarButton("tray.and.arrow.down", help: L10n.tr("selectionToolbar.action.save")) {
                    controller.performSave()
                }
                if relayManager.isActive {
                    toolbarButton("arrow.forward.square", help: L10n.tr("relay.addToQueue")) {
                        controller.performAppendToRelay()
                    }
                }
                if ProManager.AUTOMATION_ENABLED {
                    toolbarButton("gearshape.2", help: L10n.tr("selectionToolbar.action.automation")) {
                        controller.showAutomationMenu()
                    }
                }
            }

            translationCard
        }
        .padding(6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.primary.opacity(0.08))
        )
        .modifier(TranslationHostModifier())
        .fixedSize()
    }

    @ViewBuilder
    private var translationCard: some View {
        switch controller.translation {
        case .idle:
            EmptyView()
        case .translating:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.tr("quick.translation.translating"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
        case .translated(let text):
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .lineLimit(12)
                .frame(maxWidth: 320, alignment: .leading)
                .padding(8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 2)
                .padding(.bottom, 2)
        case .failed(let message):
            HStack(spacing: 8) {
                Text(message.isEmpty ? L10n.tr("quick.translation.failed") : message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: 240, alignment: .leading)
                Button(L10n.tr("quick.translation.retry")) {
                    controller.performTranslate()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 4)
        }
    }

    private func toolbarButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(ToolbarIconButtonStyle())
        .help(help)
    }
}

/// Mounts the Translation session host (macOS 15+) into this view tree — the
/// coordinator's requests are serviced by whichever mounted host is alive.
private struct TranslationHostModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.background(TranslationHostView())
        } else {
            content
        }
    }
}

private struct ToolbarIconButtonStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(configuration.isPressed
                        ? Color.primary.opacity(0.15)
                        : (isHovered ? Color.primary.opacity(0.08) : .clear))
            )
            .onHover { isHovered = $0 }
    }
}
