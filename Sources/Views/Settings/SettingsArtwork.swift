import Carbon
import SwiftUI

/// Transparent artwork layers share the same 324 × 198 canvas. All controls,
/// labels and sample records are native views, independent of these images.
enum SettingsArtwork: String, CaseIterable {
    case memo, photo, clip, vista, desktop
    case desktopDark = "desktop-dark"

    var url: URL? {
        Bundle.pasteMemoResources.url(forResource: rawValue, withExtension: "png", subdirectory: "Resources/Settings")
    }

    @MainActor static let cache = SettingsArtworkCache()

    @MainActor @ViewBuilder var image: some View {
        if let image = Self.cache.image(for: self) {
            Image(nsImage: image).resizable().interpolation(.high)
        }
    }
}

@MainActor
final class SettingsArtworkCache {
    private(set) var loaded: [SettingsArtwork: NSImage] = [:]

    func image(for layer: SettingsArtwork) -> NSImage? {
        if let image = loaded[layer] { return image }
        guard let url = layer.url, let image = NSImage(contentsOf: url) else { return nil }
        loaded[layer] = image
        return image
    }
}

struct MonitoringBanner: View {
    @Binding var enabled: Bool
    @Environment(\.settingsLayout) private var layout
    @Environment(\.settingsPalette) private var palette
    @EnvironmentObject private var nav: SettingsNavigationModel
    @Environment(\.studioAccent) private var accent
    @AppStorage("hotkeyKeyCode") private var code = 0x09
    @AppStorage("hotkeyModifiers") private var modifiers = cmdKey | shiftKey

    var body: some View {
        let paper = accent.paper
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Circle().fill(enabled ? Color.pm(palette.dark ? 0x45db88 : 0x179358) : palette.muted)
                        .frame(width: 7, height: 7)
                        .padding(3)
                        .background(.green.opacity(enabled ? 0.1 : 0), in: Circle())
                    Text(L10n.tr(enabled ? "settings.recording" : "settings.paused"))
                        .foregroundStyle(palette.muted)
                        .font(.system(size: 12.5, weight: .medium))
                }
                .frame(height: 18)
                .padding(.bottom, 6)
                Toggle(isOn: $enabled) {
                    Text(L10n.tr("settings.clipboardMonitoring"))
                        .font(.system(size: layout.small ? 20 : 25, weight: .semibold))
                        .tracking(-0.7).fixedSize(horizontal: false, vertical: true).offset(y: -0.5)
                }
                .toggleStyle(SettingsSwitch(compact: true))
                .frame(minHeight: 30)
                shortcut.padding(.top, layout.small ? 10 : 18)
            }
            .layoutPriority(1)
            .padding(.leading, layout.small ? 16 : 26)
            .padding(.vertical, layout.small ? 18 : 23)
            .padding(.trailing, 12)
            Color.clear.frame(maxWidth: .infinity).frame(height: 120)
                .overlay(alignment: .trailing) {
                    GeometryReader { proxy in
                        let scale = min(layout.small ? 0.68 : (layout.content <= 610 ? 0.84 : 1), proxy.size.width / 324)
                        BannerIllustration(enabled: enabled)
                            .frame(width: 324, height: 198)
                            .scaleEffect(scale, anchor: .trailing)
                            .position(x: proxy.size.width - 162, y: 60)
                    }
                }
                .padding(.trailing, layout.small ? -5 : 8)
        }
        .frame(minHeight: layout.small ? 135 : (layout.content <= 610 ? 155 : 175))
        .background {
            LinearGradient(colors: palette.dark ? [.pm(paper.dark), .pm(paper.darkEnd)] : [.pm(paper.light), .pm(paper.lightEnd)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if !palette.dark {
                RadialGradient(colors: [Color.pm(paper.glow).opacity(0.65), .clear],
                               center: UnitPoint(x: 0.94, y: -0.28), startRadius: 0, endRadius: 340)
            }
            Canvas { context, size in
                for x in stride(from: 5.0, to: size.width, by: 10) {
                    context.opacity = 0.2 * max(0, (x / size.width - 0.22) / 0.78)
                    var path = Path()
                    for y in stride(from: 5.0, to: size.height, by: 10) {
                        path.addEllipse(in: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                    }
                    context.fill(path, with: .color(.pm(paper.speck)))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder((palette.dark ? Color.white : Color.pm(paper.speck)).opacity(0.16), lineWidth: 0.6))
    }

    private var shortcut: some View {
        let keys = shortcutDisplayParts(keyCode: code, modifiers: modifiers)
        return Button { nav.select(.quickPanel) } label: {
            HStack(spacing: 8) {
                Text(L10n.tr("settings.quickPanel")).font(.system(size: 13, weight: .medium))
                if keys.isEmpty {
                    Text(L10n.tr("settings.shortcut.none")).foregroundStyle(palette.muted)
                } else {
                    SettingsKeyCaps(keys: keys)
                }
                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(palette.muted)
            }
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(StudioPress(scale: 1.055, duration: 0.26))
    }
}

struct ThemeThumbnail: View {
    @Environment(\.settingsPalette) private var palette
    let mode: String
    let selected: Bool

    var body: some View {
        Color.clear.aspectRatio(1.62, contentMode: .fit)
            .overlay {
                GeometryReader { geometry in
                    let size = geometry.size
                    SettingsArtwork.vista.image.scaledToFill()
                        .frame(width: size.width, height: size.height)
                        .brightness(mode == "dark" ? -0.22 : 0)
                        .overlay(alignment: .trailing) {
                            if mode == "system" {
                                Color.pm(0x111328).opacity(0.44).frame(width: size.width / 2)
                            }
                        }
                        .overlay {
                            SettingsMiniature(mode: mode).frame(width: size.width * 0.74, height: size.height * 0.73)
                        }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 14).stroke(palette.accent, lineWidth: 2.5).padding(-3.75)
                }
            }
    }
}

struct SettingsMiniature: View {
    @Environment(\.settingsPalette) private var palette
    let mode: String

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            HStack(spacing: 0) {
                Color.pm(mode == "dark" ? 0x25262a : 0xf9f4ff).opacity(0.9).frame(width: w * 0.28)
                if mode != "dark" { Color.white.frame(width: w * (mode == "light" ? 0.72 : 0.22)) }
                if mode != "light" { Color.pm(0x2e2f33) }
            }
            HStack(spacing: 2) {
                ForEach([0xff6057, 0xfebc2e, 0x28c840], id: \.self) { rgb in
                    Circle().fill(Color.pm(rgb)).frame(width: w * 0.032)
                }
            }.offset(x: w * 0.06, y: h * 0.10)
            VStack(spacing: h * 0.05) {
                ForEach(0..<4) { i in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(i == 0 ? palette.accent : Color.pm(0x9090a4).opacity(0.26))
                        .frame(width: w * 0.20, height: h * 0.08)
                }
            }.offset(x: w * 0.04, y: h * 0.31)
            HStack(spacing: 0) {
                Capsule().fill(palette.accent).frame(width: w * 0.20, height: h * 0.048)
                Spacer(minLength: 0)
                ZStack {
                    RoundedRectangle(cornerRadius: 3).fill(palette.accent.gradient)
                        .frame(width: w * 0.17, height: h * 0.27).rotationEffect(.degrees(-8))
                    RoundedRectangle(cornerRadius: 2).fill(.white)
                        .frame(width: w * 0.13, height: h * 0.25).rotationEffect(.degrees(10)).offset(x: w * 0.06)
                    SettingsArtwork.vista.image.scaledToFill().frame(width: w * 0.17, height: h * 0.22)
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(.white, lineWidth: 1))
                        .rotationEffect(.degrees(-11)).offset(x: -w * 0.04)
                }
            }
            .padding(.leading, w * 0.06).padding(.trailing, w * 0.11)
            .frame(width: w * 0.62, height: h * 0.36)
            .background(palette.accent.opacity(0.24), in: RoundedRectangle(cornerRadius: 4))
            .offset(x: w * 0.33, y: h * 0.16)
            VStack(spacing: h * 0.045) {
                Capsule().fill(palette.accent)
                Capsule().fill(Color.pm(0x9090a4).opacity(0.5))
            }
            .frame(width: w * 0.087, height: h * 0.18)
            .padding(.trailing, w * 0.04)
            .frame(width: w * 0.62, height: h * 0.26, alignment: .trailing)
            .background(Color.pm(0x9090a4).opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
            .offset(x: w * 0.33, y: h * 0.6)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.19), radius: 6, y: 3)
    }
}
