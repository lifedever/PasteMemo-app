import SwiftUI

/// A single non-modal page. Both miniatures render sample data, never clipboard contents.
struct AppearanceIntroView: View {
    static let width: CGFloat = 552
    let intro: AppearanceIntro
    let onFinish: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let palette = SettingsPalette(dark: scheme == .dark, accent: intro.selection.color)
        VStack(spacing: 0) {
            Text(L10n.tr("appearanceIntro.title"))
                .font(.system(size: 24, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            Text(L10n.tr("appearanceIntro.detail"))
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 10).padding(.top, 7)

            QuickPanelPreview(shelf: false, top: false, animate: false, includeSettings: true)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .padding(.vertical, 17)

            HStack(alignment: .top, spacing: 0) {
                ForEach(SettingsAccent.allCases, id: \.self) { choice in
                    swatch(choice)
                }
            }

            HStack(spacing: 10) {
                Text(L10n.tr("appearanceIntro.hint"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(L10n.tr("appearanceIntro.later")) { onFinish(false) }
                    .keyboardShortcut(.cancelAction)
                    .modifier(StudioAction())
                    .fixedSize()
                Button(L10n.tr("appearanceIntro.confirm")) { onFinish(true) }
                    .keyboardShortcut(.defaultAction)
                    .modifier(StudioAction(prominent: true))
                    .fixedSize()
            }
            .controlSize(.large)
            .padding(.top, 16)
        }
        .padding(.horizontal, 26)
        .padding(.top, 34).padding(.bottom, 22)
        .frame(width: Self.width)
        .fixedSize(horizontal: true, vertical: true)
        .background(palette.surface.ignoresSafeArea())
        .environment(\.settingsPalette, palette)
        .tint(palette.accent)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: intro.selection)
    }

    private func swatch(_ choice: SettingsAccent) -> some View {
        let selected = choice == intro.selection
        let label = L10n.tr("settings.accent." + choice.rawValue)
        let recommended = L10n.tr("appearanceIntro.recommended")
        return Button {
            intro.selection = choice
        } label: {
            VStack(spacing: 4) {
                Circle().fill(choice.color.gradient)
                    .frame(width: 28, height: 28)
                    .overlay {
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(.white)
                                .transition(.opacity.combined(with: .scale))
                        }
                    }
                    .padding(4)
                    .overlay(Circle().strokeBorder(choice.color, lineWidth: 2).opacity(selected ? 1 : 0))
                Text(label).font(.system(size: 12, weight: selected ? .semibold : .regular))
                if choice == .orange {
                    Text(recommended).font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(choice.ink(dark: scheme == .dark))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .top)
            .contentShape(Rectangle())
        }
        .buttonStyle(StudioPress())
        .modifier(StudioHover(lift: 1, zoom: 1.04))
        .accessibilityLabel(choice == .orange ? label + ", " + recommended : label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
