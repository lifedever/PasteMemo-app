import SwiftUI

extension Color {
    static func pm(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }
}

enum SettingsAccent: String, CaseIterable {
    case orange, blue, purple, pink, teal, graphite, nativeClear

    var color: Color {
        switch self {
        case .orange: .pm(0xf36a25)
        case .blue: .pm(0x147cf7)
        case .purple: .pm(0x745bea)
        case .pink: .pm(0xdd4576)
        case .teal: .pm(0x078c81)
        case .graphite: .pm(0x646776)
        // 实色按钮和勾选标记仍需与白色文字保持对比。
        case .nativeClear: .pm(0x707070)
        }
    }
}

struct AccentSwatch: View {
    let choice: SettingsAccent

    var body: some View {
        if choice == .nativeClear {
            Circle().fill(.thinMaterial)
                .overlay(Circle().fill(LinearGradient(colors: [.white.opacity(0.52), .clear, .black.opacity(0.10)],
                                                      startPoint: .topLeading, endPoint: .bottomTrailing)))
                .overlay(Circle().strokeBorder(.primary.opacity(0.26), lineWidth: 1))
        } else {
            Circle().fill(choice.color.gradient)
        }
    }
}

struct SettingsLayout {
    var width: CGFloat = 974
    var height: CGFloat = 754
    var short: Bool { height <= 700 }
    var collapsed: Bool { width <= 711 }
    var inset: CGFloat { collapsed ? 14 : (width <= 900 ? 20 : 28) }
    var sidebar: CGFloat { collapsed ? 0 : (width <= 900 ? 210 : 243) }
    var content: CGFloat { width - sidebar - 2 * inset - 1 }
    var small: Bool { content <= 523 }
}

struct SettingsPalette {
    var dark = false
    var accent = SettingsAccent.orange.color
    var surface: Color { .pm(dark ? 0x232326 : 0xfcfcfd) }
    var card: Color { .pm(dark ? 0x303033 : 0xf4f4f6) }
    var ink: Color { .pm(dark ? 0xf3f3f7 : 0x222229) }
    var muted: Color { .pm(dark ? 0xb5b5bd : 0x65656e) }
    var hairline: Color { dark ? .white.opacity(0.11) : .pm(0x24242f).opacity(0.077) }
    var ghost: Color { dark ? .white.opacity(0.08) : .black.opacity(0.047) }
}

extension EnvironmentValues {
    @Entry var settingsLayout = SettingsLayout()
    @Entry var settingsPalette = SettingsPalette()
}

struct SettingsScrolled: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

struct SettingsPage<Content: View>: View {
    @Environment(\.settingsLayout) private var layout
    var top: CGFloat = 2
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.short ? 17 : 22) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, layout.inset)
                .padding(.top, top)
                .padding(.bottom, 30)
                .background {
                    GeometryReader { geo in
                        Color.clear.preference(key: SettingsScrolled.self,
                                               value: geo.frame(in: .scrollView).minY < -0.5)
                    }
                }
        }
        .font(.system(size: layout.content <= 418 ? 13 : 14))
        .tracking(0.14)
        .toggleStyle(SettingsSwitch())
    }
}

/// Group distributes row modifiers to each direct child, including conditional rows
/// and ForEach, without measuring text or baking a fixed height into a translated label.
struct SettingsGroup<Content: View, Header: View, Footer: View>: View {
    @Environment(\.settingsPalette) private var palette
    private let content: Content
    private let header: Header
    private let footer: Footer

    init(@ViewBuilder content: () -> Content,
         @ViewBuilder header: () -> Header = { EmptyView() },
         @ViewBuilder footer: () -> Footer = { EmptyView() }) {
        self.content = content()
        self.header = header()
        self.footer = footer()
    }

    init(_ title: String, @ViewBuilder content: () -> Content) where Header == Text, Footer == EmptyView {
        self.init(content: content, header: { Text(title) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .font(.system(size: 14, weight: .semibold))
                .frame(minHeight: 20)
                .padding(.horizontal, 5)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                Group { content }
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, minHeight: 45, alignment: .leading)
                    .overlay(alignment: .top) {
                        Rectangle().fill(palette.hairline).frame(height: 0.75).offset(y: -0.75)
                    }
            }
            .clipped()
            .padding(.horizontal, 16)
            .padding(.vertical, 1)
            .settingsCard()
            footer
                .font(.system(size: 12))
                .foregroundStyle(palette.muted)
                .frame(minHeight: 18.5)
                .padding(.horizontal, 5)
                .padding(.top, 6)
        }
    }
}

private struct SettingsSurface: ViewModifier {
    @Environment(\.settingsPalette) private var palette
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            shape.fill(palette.card)
                .overlay(shape.strokeBorder(palette.hairline, lineWidth: 1))
        }
    }
}

extension View {
    func settingsMenu() -> some View {
        menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .frame(minHeight: 27.25)
    }

    func settingsCard() -> some View { modifier(SettingsSurface(radius: 15)) }
    func settingsChip(_ radius: CGFloat = 17) -> some View {
        modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: radius, style: .continuous)))
    }
}

struct SettingsLabel: View {
    @Environment(\.settingsPalette) private var palette
    let title: String
    let hint: String

    init(_ title: String, _ hint: String) {
        self.title = L10n.tr(title)
        self.hint = L10n.tr(hint)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).frame(minHeight: 20)
            Text(hint).font(.system(size: 12)).foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 19)
        }
    }
}

struct SettingsSwitch: ToggleStyle {
    var compact = false
    @Environment(\.settingsLayout) private var layout

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: layout.small ? 9 : 15) {
                configuration.label
                if !compact { Spacer(minLength: 0) }
                SettingsThumb(on: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(StudioPress(scale: 1))
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

private struct SettingsThumb: View {
    let on: Bool
    @Environment(\.settingsPalette) private var palette
    @Environment(\.studioPressed) private var pressed
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        Capsule().fill(on ? palette.accent : .pm(palette.dark ? 0x68686d : 0xc5c6cb))
            .frame(width: 40, height: 22)
            .overlay(Capsule().strokeBorder(.black.opacity(0.07), lineWidth: 0.7))
            .overlay(alignment: .leading) {
                Capsule().fill(.white.gradient).frame(width: 22, height: 18)
                    .shadow(color: .black.opacity(0.19), radius: 1, y: 1)
                    .scaleEffect(x: pressed && !reduce ? 1.25 : 1, y: pressed && !reduce ? 1.15 : 1)
                    .animation(reduce ? nil : .snappy(duration: 0.26), value: pressed)
                    .padding(.leading, 2)
                    .offset(x: on ? 14 : 0)
            }
            .animation(reduce ? nil : .timingCurve(0.2, 0.75, 0.3, 1, duration: 0.23), value: on)
    }
}

struct SettingsMenuLabel: View {
    @Environment(\.settingsPalette) private var palette
    let value: String

    var body: some View {
        HStack(spacing: 6) {
            Text(value).font(.system(size: 13.5))
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 18, height: 18)
                .background(palette.ghost, in: Circle())
        }
        .foregroundStyle(palette.ink)
        .frame(minHeight: 27)
        .contentShape(Rectangle())
    }
}

struct SettingsPicker<Value: Hashable>: View {
    private let hideTitle: Bool
    let title: String
    @Binding var selection: Value
    let choices: [Value]
    let name: (Value) -> String

    init(_ key: String, selection: Binding<Value>, choices: [Value], hideTitle: Bool = false, name: @escaping (Value) -> String) {
        self.hideTitle = hideTitle
        title = L10n.tr(key)
        _selection = selection
        self.choices = choices
        self.name = name
    }

    var body: some View {
        HStack {
            if !hideTitle {
                Text(title)
                Spacer(minLength: 12)
            }
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(choices, id: \.self) { value in Text(name(value)).tag(value) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                SettingsMenuLabel(value: name(selection))
            }
            .settingsMenu()
            .accessibilityLabel(title)
            .accessibilityValue(name(selection))
        }
    }
}

struct SettingsSegments<Value: Hashable, Label: View>: View {
    @Environment(\.settingsPalette) private var palette
    @Environment(\.settingsLayout) private var layout
    @Binding var selection: Value
    let choices: [Value]
    @ViewBuilder let label: (Value) -> Label

    var body: some View {
        HStack(spacing: 2) {
            ForEach(choices, id: \.self) { value in
                Button { selection = value } label: {
                    label(value)
                        .font(.system(size: 13, weight: selection == value ? .semibold : .regular))
                        .padding(.horizontal, layout.content <= 418 ? 7 : 15)
                        .frame(minWidth: layout.small ? 0 : 63, minHeight: 26)
                        .contentShape(Rectangle())
                        .background {
                            if selection == value { Color.clear.settingsChip(7) }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .padding(3)
        .background(palette.ghost, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct SettingsIntro: View {
    @Environment(\.settingsPalette) private var palette
    var title = "PasteMemo"
    let subtitle: String
    var support = false

    var body: some View {
        VStack(spacing: 7) {
            if support {
                Image(systemName: "heart").font(.system(size: 46, weight: .light))
                    .foregroundStyle(palette.accent).padding(.bottom, 8)
            } else if let icon = NSApp.applicationIconImage {
                Image(nsImage: icon).resizable().frame(width: 112, height: 112)
                    .shadow(color: .orange.opacity(0.2), radius: 10, y: 6)
            }
            Text(title).font(.system(size: 22, weight: .bold))
            Text(subtitle).foregroundStyle(palette.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 30)
    }
}

struct SettingsLinkRow: View {
    let key: String
    let url: URL

    var body: some View {
        Link(destination: url) {
            HStack {
                Text(L10n.tr(key))
                Spacer()
                Image(systemName: "arrow.up.right").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SettingsKeyCaps: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(keys.indices, id: \.self) { index in
                Text(keys[index]).font(.system(size: 14)).padding(.horizontal, 5)
                    .frame(minWidth: 25, minHeight: 24).settingsChip(6)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Reserve the drag area, search and fixed About button before fitting the
/// category list. At the minimum row size only the categories scroll.
struct SidebarMetrics {
    let row: CGFloat
    let separator: CGFloat
    let spacing: CGFloat
    let reserved: CGFloat

    init(height: CGFloat, groups: [Int]) {
        let count = groups.reduce(0, +)
        let short = SettingsLayout(height: height).short
        separator = height < 620 ? 2 : (short ? 4 : 8)
        spacing = height < 620 ? 1 : 2
        let chrome: CGFloat = 16 + 10 + 33 + 55 + 6 + (short ? 44 + 9 : 51 + 13)
        let gaps = CGFloat(groups.count - 1) * (1 + 2 * separator) + CGFloat(count - groups.count) * spacing
        reserved = chrome + gaps
        row = max(29, min(short ? 34 : 37, floor((height - reserved - 6) / CGFloat(count))))
    }
}
