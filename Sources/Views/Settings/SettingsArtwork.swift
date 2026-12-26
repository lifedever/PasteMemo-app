import Carbon
import SwiftUI

/// Transparent artwork layers share the same 324 × 198 canvas. All controls,
/// labels and sample records are native views, independent of these images.
enum SettingsArtwork: String, CaseIterable {
    case note, memo, photo, clip, swatch, vista, desktop
    case desktopDark = "desktop-dark"

    var url: URL? {
        Bundle.pasteMemoResources.url(forResource: rawValue, withExtension: "png", subdirectory: "Resources/Settings")
    }

    @MainActor private static let images = Dictionary(uniqueKeysWithValues: allCases.compactMap { layer in
        layer.url.flatMap(NSImage.init(contentsOf:)).map { (layer, $0) }
    })

    @MainActor @ViewBuilder var image: some View {
        if let image = Self.images[self] {
            Image(nsImage: image).resizable().interpolation(.high)
        }
    }
}

struct MonitoringBanner: View {
    @Binding var enabled: Bool
    @Environment(\.settingsLayout) private var layout
    @Environment(\.settingsPalette) private var palette
    @EnvironmentObject private var nav: SettingsNavigationModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("hotkeyKeyCode") private var code = 0x09
    @AppStorage("hotkeyModifiers") private var modifiers = cmdKey | shiftKey

    var body: some View {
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
                        ZStack {
                            layer(.note, x: 35, angle: 9)
                            layer(.memo, x: -15, angle: -6)
                            layer(.photo, x: 47, y: 20, angle: 6)
                            layer(.clip, x: -20, angle: -8)
                            layer(.swatch, x: -44, y: 10, angle: -8)
                        }
                        .frame(width: 324, height: 198)
                        .saturation(enabled ? 1 : 0.35)
                        .scaleEffect(scale, anchor: .trailing)
                        .position(x: proxy.size.width - 162, y: 60)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: enabled)
                    }
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
                .padding(.trailing, layout.small ? -5 : 8)
        }
        .frame(minHeight: layout.small ? 135 : (layout.content <= 610 ? 155 : 175))
        .background {
            LinearGradient(colors: palette.dark ? [.pm(0x443125), .pm(0x5f3828)] : [.pm(0xfff4e4), .pm(0xffdfca)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            if !palette.dark {
                RadialGradient(colors: [Color.pm(0xfff4c8).opacity(0.65), .clear],
                               center: UnitPoint(x: 0.94, y: -0.28), startRadius: 0, endRadius: 340)
            }
            Canvas { context, size in
                for x in stride(from: 5.0, to: size.width, by: 10) {
                    context.opacity = 0.25 * max(0, (x / size.width - 0.22) / 0.78)
                    var path = Path()
                    for y in stride(from: 5.0, to: size.height, by: 10) {
                        path.addEllipse(in: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                    }
                    context.fill(path, with: .color(.pm(0xb5784d)))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Color.pm(0xa55025).opacity(0.12), lineWidth: 0.6))
    }

    private func layer(_ image: SettingsArtwork, x: CGFloat, y: CGFloat = 0, angle: Double) -> some View {
        image.image.rotationEffect(.degrees(enabled ? 0 : angle))
            .offset(x: enabled ? 0 : x, y: enabled ? 0 : y)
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
        .buttonStyle(.plain)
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
                            miniature.frame(width: size.width * 0.7, height: size.height * 0.71)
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

    private var miniature: some View {
        GeometryReader { proxy in
            let w = proxy.size.width, h = proxy.size.height
            HStack(spacing: 0) {
                Color.pm(mode == "dark" ? 0x25262a : 0xf9f4ff).opacity(0.9).frame(width: w * 0.32)
                if mode != "dark" { Color.white.frame(width: w * (mode == "light" ? 0.68 : 0.18)) }
                if mode != "light" { Color.pm(0x2e2f33) }
            }
            HStack(spacing: 2) {
                ForEach([0xff6057, 0xfebc2e, 0x28c840], id: \.self) { rgb in
                    Circle().fill(Color.pm(rgb)).frame(width: w * 0.032)
                }
            }.offset(x: w * 0.06, y: h * 0.10)
            VStack(spacing: h * 0.05) {
                ForEach(0..<3) { i in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(i == 0 ? palette.accent : Color.pm(0x9090a4).opacity(0.26))
                        .frame(width: w * 0.24, height: h * 0.08)
                }
            }.offset(x: w * 0.04, y: h * 0.31)
            VStack(spacing: h * 0.025) {
                ForEach(0..<2) { i in
                    RoundedRectangle(cornerRadius: 4)
                        .fill(i == 0 ? Color.pm(0xff9d5e).opacity(0.62) : Color.pm(0x9090a4).opacity(0.26))
                        .frame(width: w * 0.52, height: h * 0.22)
                }
            }.offset(x: w * 0.4, y: h * 0.22)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.19), radius: 6, y: 3)
    }
}
