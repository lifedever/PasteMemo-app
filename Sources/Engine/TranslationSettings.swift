import Foundation

/// Cache/state key for one translation: a clip item translated into one target
/// language. Lives outside the macOS 15 availability gate because non-gated
/// call sites (command palette conditions, key handler) need to construct it.
struct TranslationKey: Hashable {
    let itemID: String
    let targetLanguage: String
}

/// Settings and shared helpers for the translation feature. Deliberately not
/// gated on macOS 15 so that entry-point code compiled for macOS 14 can query
/// `isEnabled`/`sourceText` without touching the Translation framework.
enum TranslationSettings {
    static let enabledKey = "translationEnabled"
    /// BCP-47 identifier (e.g. "zh-Hans", "ja"). Empty string = follow the
    /// app UI language.
    static let targetLanguageKey = "translationTargetLanguage"

    /// The Translation framework requires macOS 15. On macOS 14 every entry
    /// point (shortcut, palette action, settings section, preview card) is
    /// hidden based on this.
    static var isPlatformSupported: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    // 默认开：翻译是纯按需动作（用户按 ⌘I 才跑），没有后台开销，
    // 不同于默认关的后台 OCR。
    static var isEnabled: Bool {
        guard isPlatformSupported else { return false }
        return UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Effective target language identifier. Falls back to the app UI language
    /// when the user hasn't picked one, so switching the app language moves the
    /// default along with it (resolved lazily, never written back).
    @MainActor
    static var resolvedTargetIdentifier: String {
        let stored = UserDefaults.standard.string(forKey: targetLanguageKey) ?? ""
        if !stored.isEmpty { return stored }
        let appLanguage = LanguageManager.shared.current
        if !appLanguage.isEmpty { return appLanguage }
        return Locale.current.language.minimalIdentifier
    }

    /// The text a translation of this item should operate on, or nil when the
    /// item has nothing translatable (binary files, colors, empty content).
    static func sourceText(for item: ClipItem) -> String? {
        let type = item.contentType
        if type == .image {
            guard let ocr = item.ocrText, !ocr.isEmpty else { return nil }
            return ocr
        }
        if type.isFileBased || type == .color { return nil }
        let content = item.content
        return content.isEmpty ? nil : content
    }
}
