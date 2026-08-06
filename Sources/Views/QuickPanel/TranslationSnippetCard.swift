import SwiftUI

/// Preview-pane card showing the state of the current clip's translation
/// (⌘I / palette "Translate"). Renders nothing until the user asks for a
/// translation; then spinner → translated text (or error + retry).
///
/// A separate `@available` struct rather than part of `QuickPreviewPane`:
/// the pane is compiled for macOS 14 and can't hold gated stored properties
/// like the coordinator reference.
@available(macOS 15.0, *)
struct TranslationSnippetCard: View {
    let item: ClipItem
    var searchText: String = ""

    @ObservedObject private var coordinator = AppleTranslationCoordinator.shared
    // Both only observed so the card re-renders when the target language (or
    // the app language it defaults to) changes; the effective value always
    // comes from TranslationSettings.
    @AppStorage(TranslationSettings.targetLanguageKey) private var storedTargetLanguage = ""
    @ObservedObject private var languageManager = LanguageManager.shared

    @State private var cardWidth: CGFloat = 0

    private var key: TranslationKey {
        TranslationKey(
            itemID: item.itemID,
            targetLanguage: TranslationSettings.resolvedTargetIdentifier
        )
    }

    /// Target language shown in the header, localized to the app UI language.
    private var targetLanguageName: String {
        let identifier = key.targetLanguage
        return Locale(identifier: languageManager.current)
            .localizedString(forIdentifier: identifier) ?? identifier
    }

    var body: some View {
        switch coordinator.state(for: key) {
        case nil:
            EmptyView()
        case .translating:
            card {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.tr("quick.translation.translating"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        case .failed(let message):
            card {
                HStack(spacing: 8) {
                    Text(message.isEmpty ? L10n.tr("quick.translation.failed") : message)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button(L10n.tr("quick.translation.retry")) {
                        retry()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
            }
        case .ready(let text):
            card {
                // Same TextKit rendering rationale as ocrSnippetCard: lazy
                // layout, measured height, 120pt cap with internal scrolling.
                NativeTextView(
                    text: text,
                    allowRichRender: false,
                    itemID: item.itemID,
                    searchText: searchText,
                    fontSize: 12,
                    textColor: .labelColor
                )
                .id(item.persistentModelID)
                .frame(height: cardWidth > 0
                    ? min(max(NativeTextView.measuredHeight(text: text, width: cardWidth, fontSize: 12), 36), 120)
                    : 56)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { width in
                    cardWidth = width
                }
                .padding(.horizontal, 10)

                Text(L10n.tr("quick.translation.pasteHint"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            } trailing: {
                Button(L10n.tr("detail.ocr.copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    private func retry() {
        guard let source = TranslationSettings.sourceText(for: item) else { return }
        let itemID = item.itemID
        let targetID = key.targetLanguage
        Task { @MainActor in
            try? await AppleTranslationCoordinator.shared.translate(
                text: source,
                itemID: itemID,
                target: Locale.Language(identifier: targetID)
            )
        }
    }

    private func card(
        @ViewBuilder content: () -> some View,
        @ViewBuilder trailing: () -> some View = { EmptyView() }
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(L10n.tr("quick.translation"))
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                Text(targetLanguageName)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                trailing()
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            content()
        }
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(0.05))
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
