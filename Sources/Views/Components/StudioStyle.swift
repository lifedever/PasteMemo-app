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

    var paper: Paper {
        switch self {
        case .orange: Paper(0xfff6e9, 0xf9e1ce, 0x3a302a, 0x5b382c, 0xfff4c8, 0xb5784d, 0xffac4d, 0xf47b33, 0xe5551b, 0xffb943)
        case .blue: Paper(0xf1f8ff, 0xd6e8fe, 0x202e40, 0x203f65, 0xe2f8ff, 0x56769c, 0x77ccff, 0x3089ef, 0x135dce, 0x69c6ff)
        case .purple: Paper(0xf7f5ff, 0xe2dcfc, 0x302b40, 0x433465, 0xffe9f4, 0x8065a4, 0xbf9dfe, 0x8967e4, 0x5841c2, 0xc5a5f8)
        case .pink: Paper(0xfff5f5, 0xf8dce6, 0x3a2831, 0x603043, 0xfff0e2, 0x9d536e, 0xff9e95, 0xe4587e, 0xb23161, 0xff9f9e)
        case .teal: Paper(0xeffaf7, 0xccebe6, 0x203331, 0x194842, 0xe4fbdd, 0x437d76, 0x63d4bd, 0x17a494, 0x08766f, 0x75dac3)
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
        let tint = accent.color.opacity(dark ? 0.32 : (glass ? 0.23 : 0.14))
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
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var pulse = false

    func body(content: Content) -> some View {
        let popup = kind == .popup
        let animate = !reduce && enabled
        let animatedContent = content
            .keyframeAnimator(initialValue: CGFloat(0), trigger: pulse) { view, value in
                let amount = animate ? value : 0
                view.scaleEffect(1 - (popup ? 0.035 : 0.013) * amount)
                    .offset(y: 6 * amount)
                    .opacity(1 - Double(amount))
            } keyframes: { _ in
                MoveKeyframe(CGFloat(1))
                LinearKeyframe(CGFloat(0), duration: popup ? 0.18 : 0.22,
                               timingCurve: .bezier(startControlPoint: popup ? .init(x: 0.25, y: 0.6) : .init(x: 0.22, y: 0.72),
                                                    endControlPoint: .init(x: popup ? 0.2 : 0.18, y: 1)))
            }
        if kind == .quickPanel {
            animatedContent.onReceive(NotificationCenter.default.publisher(for: .quickPanelDidShow)) { _ in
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

    var body: some View {
        StudioSelection(accent: accent, radius: 12)
            .opacity(selected ? 1 : 0)
            .animation(reduce ? nil : .easeOut(duration: 0.13), value: selected)
    }
}
