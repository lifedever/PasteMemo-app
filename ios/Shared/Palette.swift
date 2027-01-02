import SwiftUI

enum MobileAccent: String, CaseIterable {
    case orange, blue, purple, pink, teal, graphite, nativeClear

    var paper: (Color, Color, Color) {
        switch self {
        case .orange: (Color(rgb: 0xffac4d), Color(rgb: 0xf47b33), Color(rgb: 0xe5551b))
        case .blue: (Color(rgb: 0x77ccff), Color(rgb: 0x3089ef), Color(rgb: 0x135dce))
        case .purple: (Color(rgb: 0xbf9dfe), Color(rgb: 0x8967e4), Color(rgb: 0x5841c2))
        case .pink: (Color(rgb: 0xff9e95), Color(rgb: 0xe4587e), Color(rgb: 0xb23161))
        case .teal: (Color(rgb: 0x63d4bd), Color(rgb: 0x17a494), Color(rgb: 0x08766f))
        case .graphite: (Color(rgb: 0xa7aeba), Color(rgb: 0x777d8f), Color(rgb: 0x494d5a))
        case .nativeClear: (Color(rgb: 0xffffff), Color(rgb: 0x999999), Color(rgb: 0x545454))
        }
    }

    var color: Color {
        switch self {
        case .orange: Color(rgb: 0xf36a25)
        case .blue: Color(rgb: 0x147cf7)
        case .purple: Color(rgb: 0x745bea)
        case .pink: Color(rgb: 0xdd4576)
        case .teal: Color(rgb: 0x078c81)
        case .graphite: Color(rgb: 0x646776)
        case .nativeClear: Color(rgb: 0x707070)
        }
    }

    func ink(_ scheme: ColorScheme) -> Color {
        let night = scheme == .dark
        switch self {
        case .orange: return Color(rgb: night ? 0xffac4d : 0xba4505)
        case .blue: return Color(rgb: night ? 0x77ccff : 0x005ec7)
        case .purple: return Color(rgb: night ? 0xbf9dfe : 0x6742c8)
        case .pink: return Color(rgb: night ? 0xff9e95 : 0xb32860)
        case .teal: return Color(rgb: night ? 0x63d4bd : 0x067d76)
        case .graphite: return Color(rgb: night ? 0xa7aeba : 0x494c5f)
        case .nativeClear: return .primary
        }
    }
}

private extension Color {
    init(rgb: Int) {
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

// Each extension reads only the shared accent in its own existing App Group.
enum ExtensionPalette: String, CaseIterable {
    case inbox = "group.com.lifedever.pastememo.inbox"
    case phrases = "group.com.lifedever.pastememo.phrases"

    private static let key = "appearance.accent"
    private var defaults: UserDefaults? {
        guard FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: rawValue) != nil
        else { return nil }
        return UserDefaults(suiteName: rawValue)
    }

    static func publish(_ accent: MobileAccent) {
        for suite in allCases { suite.defaults?.set(accent.rawValue, forKey: key) }
    }

    var tint: UIColor {
        let accent = defaults?.string(forKey: Self.key).flatMap(MobileAccent.init(rawValue:)) ?? .orange
        return UIColor { traits in
            if accent == .nativeClear { return .label }
            return UIColor(accent.ink(traits.userInterfaceStyle == .dark ? .dark : .light))
        }
    }
}
