import SwiftUI

/// Sample artwork only. The two windows follow the draft accent without reading
/// the user's history, modifying the actual panel or registering shortcuts.
struct AppearancePreview: View {
    let presentation: QuickPanelPresentation
    let top: Bool
    @Environment(\.settingsPalette) private var palette
    @Environment(\.studioAccent) private var accent
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shelf: Bool { presentation == .shelf }
    private var split: Bool { presentation == .window }
    private var ink: Color { accent.ink(dark: palette.dark) }

    var body: some View {
        ZStack {
            backdrop
            SettingsMiniature(mode: palette.dark ? "dark" : "light")
                .frame(width: 228, height: 139)
                .blur(radius: opaque ? 0 : 0.6)
                .rotationEffect(.degrees(shelf ? 0 : -6))
                .offset(x: shelf ? -38 : -125, y: shelf ? (top ? 31 : -4) : -2)
                .shadow(color: .black.opacity(0.09), radius: 12, y: 8)

            if shelf {
                strip.offset(y: top ? -26 : 36)
                    .transition(.move(edge: top ? .top : .bottom).combined(with: .opacity))
            } else {
                window.offset(x: split ? 72 : 61, y: 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(palette.ink)
        .lineLimit(1)
        .clipped()
        .transaction { if reduceMotion { $0.animation = nil } }
    }

    private var backdrop: some View {
        let colors = accent.paper
        let base = Color.pm(palette.dark ? colors.dark : colors.light)
        let shade = Color.pm(palette.dark ? colors.darkEnd : colors.lightEnd)
        return ZStack {
            LinearGradient(colors: [shade, base, shade], startPoint: .topLeading, endPoint: .bottomTrailing)
            // Two folds, lit from opposite sides. Both derive from the selected accent.
            Ribbon().fill(LinearGradient(colors: [Color.pm(colors.top), shade, base],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                .opacity(palette.dark ? 0.38 : 0.64)
            Ribbon().fill(LinearGradient(colors: [accent.color, Color.pm(colors.top), base],
                                          startPoint: .trailing, endPoint: .bottomLeading))
                .scaleEffect(x: -1, y: 1).offset(y: 23)
                .opacity(palette.dark ? 0.44 : 0.72)
            LinearGradient(colors: [.clear, palette.surface], startPoint: UnitPoint(x: 0.5, y: 0.56), endPoint: .bottom)
        }
    }

    private struct Ribbon: Shape {
        func path(in rect: CGRect) -> Path {
            let w = rect.width, h = rect.height
            var p = Path()
            p.move(to: CGPoint(x: 0, y: h * 0.18))
            p.addCurve(to: CGPoint(x: w, y: h * 0.76),
                       control1: CGPoint(x: w * 0.44, y: h * 0.24),
                       control2: CGPoint(x: w * 0.49, y: h * 1.28))
            p.addLine(to: CGPoint(x: w, y: h))
            p.addLine(to: CGPoint(x: 0, y: h))
            p.closeSubpath()
            return p
        }
    }

    private var panel: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        return shape.fill(palette.surface.opacity(opaque ? 1 : 0.94))
            .overlay { QuickPanelLighting().clipShape(shape) }
            .overlay { shape.strokeBorder(.white.opacity(palette.dark ? 0.18 : 0.85), lineWidth: 0.8) }
            .shadow(color: .black.opacity(palette.dark ? 0.38 : 0.17), radius: 12, y: 7)
            .shadow(color: .black.opacity(0.09), radius: 1, y: 1)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
            Text(L10n.tr("settings.sample.search"))
            Spacer(minLength: 0)
            HStack(spacing: 1) {
                ForEach(QuickPanelPresentation.allCases, id: \.self) { mode in
                    Image(systemName: mode.symbol)
                        .foregroundStyle(mode == presentation ? ink : palette.muted)
                        .frame(width: 22, height: 16)
                        .background(mode == presentation ? palette.accent.opacity(0.18) : .clear, in: Capsule())
                }
            }
            .padding(2).background(palette.ghost, in: Capsule())
            Image(systemName: "ellipsis")
        }
        .foregroundStyle(palette.muted)
        .padding(.horizontal, 5)
    }

    private var photo: some View {
        Color.clear.overlay { SettingsArtwork.vista.image.scaledToFill() }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    private var window: some View {
        VStack(spacing: 7) {
            header
            HStack(spacing: 7) {
                VStack(spacing: 2) {
                    ForEach(QuickPanelPreview.Sample.allCases, id: \.self) { item in
                        HStack(spacing: 7) {
                            Group {
                                if item == .photo {
                                    photo.frame(width: 19, height: 17)
                                } else if item == .color {
                                    RoundedRectangle(cornerRadius: 4).fill(accent.color).frame(width: 14, height: 14)
                                } else {
                                    Image(systemName: item.symbol).foregroundStyle(palette.muted)
                                }
                            }.frame(width: 19)
                            Text(item == .color ? L10n.tr("settings.accent." + accent.rawValue) : item.title)
                            Spacer(minLength: 0)
                            if item == .photo {
                                Image(systemName: "pin.fill").font(.system(size: 8)).foregroundStyle(ink)
                            }
                        }
                        .padding(.horizontal, 6).frame(height: 22)
                        .background(item == .photo ? palette.accent.opacity(0.17) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                    }
                }
                if split {
                    photo.frame(width: 154, height: 94)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .trailing)))
                }
            }
            HStack {
                Image(systemName: "clipboard").frame(width: 22, height: 20)
                    .background(palette.ghost, in: Capsule())
                Spacer()
                HStack(spacing: 6) {
                    Text(L10n.tr("quick.actions"))
                    Text(verbatim: "⌘K")
                    HStack(spacing: 4) {
                        Text(L10n.tr("quick.pasteAction"))
                        Image(systemName: "return")
                    }
                    .padding(.horizontal, 6).frame(height: 17)
                    .foregroundStyle(ink)
                    .background(palette.accent.opacity(0.17), in: Capsule())
                }
                .padding(.leading, 8).padding(2).background(palette.ghost, in: Capsule())
            }
            .font(.system(size: 9, weight: .medium)).foregroundStyle(palette.muted)
        }
        .padding(9)
        .frame(width: split ? 343 : 284)
        .background(panel)
    }

    private var strip: some View {
        VStack(spacing: 7) {
            header
            HStack(spacing: 7) {
                ForEach(QuickPanelPreview.Sample.allCases, id: \.self) { item in
                    VStack(spacing: 6) {
                        switch item {
                        case .photo: photo
                        case .color: RoundedRectangle(cornerRadius: 5).fill(accent.color.gradient)
                        default: Image(systemName: item.symbol).font(.system(size: 20)).foregroundStyle(palette.muted)
                        }
                        Text(item == .color ? L10n.tr("settings.accent." + accent.rawValue) : item.title)
                    }
                    .padding(6)
                    .frame(maxWidth: .infinity).frame(height: 70)
                    .background(palette.surface, in: RoundedRectangle(cornerRadius: 9))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(item == .photo ? palette.accent : palette.hairline,
                                          lineWidth: item == .photo ? 1.6 : 0.6)
                    }
                }
            }
        }
        .padding(9)
        .frame(width: 520)
        .background(panel)
    }
}
