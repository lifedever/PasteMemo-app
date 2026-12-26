import SwiftUI

extension Color {
    static func pm(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }
}

enum SettingsAccent: String, CaseIterable {
    case orange, blue, purple, pink, teal, graphite

    var color: Color {
        switch self {
        case .orange: .pm(0xf36a25)
        case .blue: .pm(0x147cf7)
        case .purple: .pm(0x745bea)
        case .pink: .pm(0xdd4576)
        case .teal: .pm(0x078c81)
        case .graphite: .pm(0x646776)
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
    var card: Color { .pm(dark ? 0x303033 : 0xf5f5f7) }
    var ink: Color { .pm(dark ? 0xf3f3f7 : 0x222229) }
    var muted: Color { .pm(dark ? 0xb5b5bd : 0x6d6d76) }
    var chip: Color { dark ? .pm(0x48484c) : .white }
    var hairline: Color { dark ? .white.opacity(0.11) : .pm(0x24242f).opacity(0.077) }
    var ghost: Color { dark ? .white.opacity(0.08) : .black.opacity(0.047) }
}

extension EnvironmentValues {
    @Entry var settingsLayout = SettingsLayout()
    @Entry var settingsPalette = SettingsPalette()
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
    let isChip: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content.background {
            shape.fill(isChip ? palette.chip : palette.card)
                .overlay(shape.strokeBorder(palette.hairline, lineWidth: 1))
                .compositingGroup()
                .shadow(color: .black.opacity(isChip ? 0.08 : 0), radius: 1, y: 1)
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

    func settingsCard() -> some View { modifier(SettingsSurface(radius: 15, isChip: false)) }
    func settingsChip(_ radius: CGFloat = 17) -> some View {
        modifier(SettingsSurface(radius: radius, isChip: true))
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
    @Environment(\.settingsPalette) private var palette
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var compact = false
    @Environment(\.settingsLayout) private var layout

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: layout.small ? 9 : 15) {
                configuration.label
                if !compact { Spacer(minLength: 0) }
                Capsule().fill(configuration.isOn ? palette.accent : .pm(palette.dark ? 0x68686d : 0xc5c6cb))
                    .frame(width: 36, height: 21)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(.white).frame(width: 17, height: 17)
                            .shadow(color: .black.opacity(0.19), radius: 1, y: 1)
                            .padding(2)
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: configuration.isOn)
            }
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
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
