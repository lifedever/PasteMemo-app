import SwiftUI

/// A view's own hosting root reads the existing setting. AppKit table cells and
/// floating panels don't inherit environment values from the main SwiftUI scene.
struct StudioTint: ViewModifier {
    @AppStorage("settingsAccent") private var accent = SettingsAccent.orange

    func body(content: Content) -> some View {
        content.tint(accent.color).environment(\.studioAccent, accent)
    }
}

extension EnvironmentValues {
    @Entry var studioAccent = SettingsAccent.orange
    @Entry var studioPressed = false
}

extension SettingsAccent {
    struct Paper {
        let light, lightEnd, dark, darkEnd, glow, speck, top, middle, bottom, tab: Int
        init(_ light: Int, _ lightEnd: Int, _ dark: Int, _ darkEnd: Int, _ glow: Int,
             _ speck: Int, _ top: Int, _ middle: Int, _ bottom: Int, _ tab: Int) {
            self.light = light
            self.lightEnd = lightEnd
            self.dark = dark
            self.darkEnd = darkEnd
            self.glow = glow
            self.speck = speck
            self.top = top
            self.middle = middle
            self.bottom = bottom
            self.tab = tab
        }
    }

    func selectionTint(dark: Bool, glass: Bool) -> Color {
        if self == .nativeClear {
            return dark ? .white.opacity(0.14) : .black.opacity(0.07)
        }
        return color.opacity(dark ? 0.32 : (glass ? 0.23 : 0.14))
    }

    var paper: Paper {
        switch self {
        case .orange: Paper(0xfff6e9, 0xf9e1ce, 0x3a302a, 0x5b382c, 0xfff4c8, 0xb5784d, 0xffac4d, 0xf47b33, 0xe5551b, 0xffb943)
        case .blue: Paper(0xf1f8ff, 0xd6e8fe, 0x202e40, 0x203f65, 0xe2f8ff, 0x56769c, 0x77ccff, 0x3089ef, 0x135dce, 0x69c6ff)
        case .purple: Paper(0xf7f5ff, 0xe2dcfc, 0x302b40, 0x433465, 0xffe9f4, 0x8065a4, 0xbf9dfe, 0x8967e4, 0x5841c2, 0xc5a5f8)
        case .pink: Paper(0xfff5f5, 0xf8dce6, 0x3a2831, 0x603043, 0xfff0e2, 0x9d536e, 0xff9e95, 0xe4587e, 0xb23161, 0xff9f9e)
        case .teal: Paper(0xeffaf7, 0xccebe6, 0x203331, 0x194842, 0xe4fbdd, 0x437d76, 0x63d4bd, 0x17a494, 0x08766f, 0x75dac3)
        case .nativeClear: Paper(0xfafafa, 0xe9e9e9, 0x292929, 0x414141, 0xffffff, 0x737373, 0xffffff, 0x999999, 0x545454, 0xcacaca)
        case .graphite: Paper(0xf6f6f8, 0xe0e1e8, 0x303136, 0x444651, 0xf9fafc, 0x666a78, 0xa7aeba, 0x777d8f, 0x494d5a, 0xb1b5bf)
        }
    }

    func ink(dark: Bool) -> Color {
        if dark { return .pm(paper.top) }
        switch self {
        case .orange: return .pm(0xba4505)
        case .blue: return .pm(0x005ec7)
        case .purple: return .pm(0x6742c8)
        case .pink: return .pm(0xb32860)
        case .teal: return .pm(0x067d76)
        case .nativeClear: return .black
        case .graphite: return .pm(0x494c5f)
        }
    }
}

struct StudioSelection: View {
    let accent: SettingsAccent
    var radius: CGFloat = 11
    var glass = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let dark = scheme == .dark
        let tint = accent.selectionTint(dark: dark, glass: glass)
        Group {
            if #available(macOS 26, *), glass, !solid {
                Color.clear.glassEffect(.regular.tint(tint), in: shape)
            } else {
                shape.fill(tint)
            }
        }
        .overlay(shape.strokeBorder(accent.color.opacity(contrast == .increased ? 0.85 : 0.16), lineWidth: 0.75))
        .allowsHitTesting(false)
    }
}

/// Press feedback doesn't insert a gesture recognizer or defer the button action.
struct StudioPress: ButtonStyle {
    var scale: CGFloat = 0.955
    var duration = 0.20
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .environment(\.studioPressed, configuration.isPressed)
            .opacity(enabled ? (configuration.isPressed ? 0.84 : 1) : 0.42)
            .animation(reduce ? nil : .easeOut(duration: 0.13), value: configuration.isPressed)
            .scaleEffect(configuration.isPressed && !reduce ? scale : 1)
            .animation(reduce ? nil : .timingCurve(0.18, 0.66, 0.24, 1.3, duration: duration),
                       value: configuration.isPressed)
    }
}

struct StudioHover: ViewModifier {
    var lift: CGFloat = 0
    var zoom: CGFloat = 1
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var hovering = false

    func body(content: Content) -> some View {
        content.offset(y: hovering && !reduce ? -lift : 0)
            .scaleEffect(hovering && !reduce ? zoom : 1)
            .animation(reduce ? nil : .easeOut(duration: 0.16), value: hovering)
            .onHover { hovering = $0 }
    }
}

/// The view stays mounted. In particular a warm panel can replay its entrance
/// without replacing a field editor or rebuilding the native history table.
struct StudioEntrance: ViewModifier {
    enum Kind { case window, quickPanel, popup }
    var kind: Kind = .window
    var enabled = true
    var elastic = false
    var isShelf = false
    var switched = false
    var dock: ShelfPlacement.Dock = .bottom
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var pulse = false

    func body(content: Content) -> some View {
        let popup = kind == .popup
        let spring = elastic || kind == .quickPanel
        let scale: CGFloat = spring ? (popup ? 0.065 : 0.024) : (popup ? 0.035 : 0.013)
        let shelf = isShelf
        let animate = !reduce && enabled
        let animatedContent = content
            .keyframeAnimator(initialValue: CGFloat(0), trigger: pulse) { view, value in
                let amount = animate ? value : 0
                view.scaleEffect(1 - (shelf ? 0 : scale) * amount)
                    .offset(y: (shelf ? (dock == .top ? -15 : 15) : (spring ? 13 : 6)) * amount)
                    .opacity(1 - Double(amount))
            } keyframes: { _ in
                MoveKeyframe(CGFloat(1))
                LinearKeyframe(CGFloat(spring ? -0.10 : 0), duration: spring ? 0.19 : (popup ? 0.18 : 0.22),
                               timingCurve: .bezier(startControlPoint: spring ? .init(x: 0.19, y: 0.76) : (popup ? .init(x: 0.25, y: 0.6) : .init(x: 0.22, y: 0.72)),
                                                    endControlPoint: .init(x: spring ? 0.32 : (popup ? 0.2 : 0.18), y: 1)))
                LinearKeyframe(CGFloat(0), duration: spring ? 0.07 : 0, timingCurve: .easeInOut)
            }
        if kind == .quickPanel {
            animatedContent
                .onReceive(NotificationCenter.default.publisher(for: .quickPanelDidShow)) { _ in
                    // The shelf window already slides in from the screen edge.
                    if animate && !shelf { pulse.toggle() }
                }
                .onChange(of: switched) {
                    if animate { pulse.toggle() }
                }
        } else {
            animatedContent.onAppear { if animate { pulse.toggle() } }
        }
    }
}

struct StudioAction: ViewModifier {
    var prominent = false
    func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            if prominent { content.buttonStyle(.glassProminent) }
            else { content.buttonStyle(.glass) }
        } else if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

/// The same geometry is used for mouse and keyboard selection.
struct HistorySelection: View {
    let selected: Bool
    @Environment(\.studioAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let light = scheme == .light && contrast == .standard
        let colors = light
            ? [accent.color.opacity(0.17), accent.color.opacity(0.08)]
            : [accent.color.opacity(0.16), accent.color.opacity(0.035)]
        RoundedRectangle(cornerRadius: 13, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
            .background(.primary.opacity(light ? 0 : 0.075), in: RoundedRectangle(cornerRadius: 13))
            .opacity(selected ? 1 : 0)
            .scaleEffect(selected || reduce ? 1 : 0.982)
            .animation(reduce ? nil : .spring(duration: 0.20, bounce: 0.16), value: selected)
            .allowsHitTesting(false)
    }
}

/// Fixed hit area inside a shared glass surface. The symbol and its hit target
/// move together on press, without resizing the surrounding toolbar.
struct StudioIcon: View {
    let symbol: String
    let title: String
    var active = false
    var size: CGFloat = 32
    let action: () -> Void
    @Environment(\.studioAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size >= 30 ? 14 : 12.5, weight: .medium))
                .foregroundStyle(active ? accent.ink(dark: scheme == .dark) : Color.primary.opacity(0.86))
                .frame(width: size, height: size)
                .background(active ? accent.color.opacity(0.16) : Color.primary.opacity(hover ? 0.07 : 0), in: Circle())
                .animation(reduce ? nil : .easeOut(duration: 0.13), value: hover)
                .contentShape(Rectangle())
        }
        .buttonStyle(StudioPress())
        .accessibilityLabel(title)
        .help(title)
        .onHover { hover = $0 }
    }
}

struct StudioKey: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .frame(minWidth: 22, minHeight: 18)
            .background(.background.opacity(0.64), in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.09), lineWidth: 0.6))
            .shadow(color: .black.opacity(0.06), radius: 1, y: 1)
    }
}

extension ClipContentType {
    var studioIcon: String {
        switch self {
        case .text: "textformat"
        case .color: "paintpalette"
        default: icon
        }
    }
}

/// The system localizes textformat to a two-character word in Chinese.
struct StudioGlyph: View {
    let symbol: String
    let size: CGFloat
    var body: some View {
        if symbol == "textformat" {
            Text(verbatim: "T").font(.system(size: size * 1.15, weight: .medium, design: .serif))
        } else {
            Image(systemName: symbol).font(.system(size: size))
        }
    }
}
