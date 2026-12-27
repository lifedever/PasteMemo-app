import SwiftUI

struct SensitiveMask<Content: View>: View {
    let itemID: String
    let reveal: PreviewReveal
    private var isRevealed: Bool { reveal.itemID == itemID }
    private let content: () -> Content
    private var isOptionPressed: Bool { OptionKeyMonitor.shared.isOptionPressed }

    private static var AUTO_HIDE_SECONDS: TimeInterval { 30 }

    init(itemID: String, reveal: PreviewReveal, @ViewBuilder content: @escaping () -> Content) {
        self.itemID = itemID
        self.reveal = reveal
        self.content = content
    }

    var body: some View {
        ZStack {
            if isRevealed || isOptionPressed {
                revealedView
            } else {
                maskedView
            }
        }
        .onDisappear { reveal.hide(itemID) }
    }

    private var maskedView: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 36))
                .foregroundStyle(.orange.opacity(0.6))

            Text(L10n.tr("sensitive.masked"))
                .font(.system(size: 15, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)

            Text(L10n.tr("sensitive.optionHint"))
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)

            Button {
                reveal.itemID = itemID
            } label: {
                Label(L10n.tr("sensitive.reveal"), systemImage: "eye")
                    .font(.system(size: 12))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var revealedView: some View {
        VStack(alignment: .leading, spacing: 4) {
            if isRevealed {
                HStack {
                    Spacer()
                    Button { reveal.hide(itemID) } label: {
                        Label(L10n.tr("sensitive.hide"), systemImage: "eye.slash")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            content()
        }
        .task(id: isRevealed) {
            guard isRevealed else { return }
            do { try await Task.sleep(for: .seconds(Self.AUTO_HIDE_SECONDS)) }
            catch { return }
            reveal.hide(itemID)
        }
    }
}
