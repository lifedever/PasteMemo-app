import SwiftUI
import Translation

/// Settings for the on-device translation action (⌘I in the quick panel).
/// Only mounted on macOS 15+ — the caller wraps it in `if #available`, so
/// macOS 14 never sees the section.
@available(macOS 15.0, *)
struct TranslationSettingsSection: View {
    @AppStorage(TranslationSettings.enabledKey) private var translationEnabled = true
    @AppStorage(TranslationSettings.targetLanguageKey) private var targetLanguage = ""
    @ObservedObject private var languageManager = LanguageManager.shared

    /// Runtime-enumerated from the framework — never a hardcoded list.
    @State private var supportedLanguages: [Locale.Language] = []
    @State private var targetStatus: LanguageAvailability.Status?

    var body: some View {
        Section(L10n.tr("settings.translation")) {
            Toggle(L10n.tr("settings.translation.enable"), isOn: $translationEnabled)

            if translationEnabled {
                if supportedLanguages.isEmpty {
                    HStack {
                        Text(L10n.tr("settings.translation.targetLanguage"))
                        Spacer()
                        ProgressView().controlSize(.small)
                    }
                } else {
                    Picker(L10n.tr("settings.translation.targetLanguage"), selection: $targetLanguage) {
                        // Empty tag = follow the app UI language (the resolved
                        // default in TranslationSettings).
                        Text(L10n.tr("settings.translation.followApp", displayName(for: resolvedDefaultIdentifier)))
                            .tag("")
                        Divider()
                        ForEach(sortedLanguageIdentifiers, id: \.self) { identifier in
                            Text(displayName(for: identifier)).tag(identifier)
                        }
                    }
                }

                if let status = targetStatus {
                    Text(statusHint(for: status))
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }

                Text(L10n.tr("settings.translation.hint"))
                    .font(.callout)
                    .foregroundStyle(.tertiary)
            }
        }
        .task {
            supportedLanguages = await Self.fetchSupportedLanguages()
        }
        .task(id: "\(targetLanguage)|\(languageManager.current)") {
            targetStatus = await Self.fetchStatus(targetIdentifier: resolvedIdentifier)
        }
    }

    // LanguageAvailability is not Sendable, so it must be created and used
    // within one nonisolated region instead of crossing out of the MainActor.
    private nonisolated static func fetchSupportedLanguages() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }

    /// `status(from:to:)` requires a source; English is a representative probe
    /// since Apple's models are downloaded per language, not per pair.
    private nonisolated static func fetchStatus(targetIdentifier: String) async -> LanguageAvailability.Status {
        await LanguageAvailability().status(
            from: Locale.Language(identifier: "en"),
            to: Locale.Language(identifier: targetIdentifier)
        )
    }

    private var resolvedIdentifier: String {
        targetLanguage.isEmpty ? resolvedDefaultIdentifier : targetLanguage
    }

    private var resolvedDefaultIdentifier: String {
        TranslationSettings.resolvedTargetIdentifier
    }

    private var sortedLanguageIdentifiers: [String] {
        supportedLanguages
            .map(\.minimalIdentifier)
            .sorted { displayName(for: $0).localizedCompare(displayName(for: $1)) == .orderedAscending }
    }

    private func displayName(for identifier: String) -> String {
        Locale(identifier: languageManager.current)
            .localizedString(forIdentifier: identifier) ?? identifier
    }

    private func statusHint(for status: LanguageAvailability.Status) -> String {
        switch status {
        case .installed:
            L10n.tr("settings.translation.installed")
        case .supported:
            L10n.tr("settings.translation.needsDownload")
        case .unsupported:
            L10n.tr("settings.translation.unsupported")
        @unknown default:
            ""
        }
    }
}
