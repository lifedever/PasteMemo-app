import SwiftUI

/// A single page for both the upgrade invitation and an explicit replay from Settings.
struct AppearanceIntroView: View {
    static let width: CGFloat = 620
    let intro: AppearanceIntro
    let onFinish: (Bool) -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var selection

    var body: some View {
        let palette = SettingsPalette(dark: scheme == .dark, accent: intro.selection.color)
        VStack(spacing: 0) {
            AppearancePreview(presentation: intro.presentation, top: intro.shelfAtTop)
                .frame(height: 212)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                Text(L10n.tr("appearanceIntro.title"))
                    .font(.system(size: 24, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(L10n.tr("appearanceIntro.detail"))
                    .font(.system(size: 13)).foregroundStyle(palette.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2).padding(.top, 6)

                HStack(spacing: 9) {
                    HStack(alignment: .top, spacing: 8) {
                        numberBadge(1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("appearanceIntro.chooseColor"))
                                .font(.system(size: 14, weight: .medium))
                                .frame(minHeight: 20)
                                .accessibilityAddTraits(.isHeader)
                            HStack(spacing: 5) {
                                Text(L10n.tr("settings.accent." + intro.selection.rawValue))
                                    .foregroundStyle(palette.muted)
                                if intro.selection == .orange {
                                    Text(L10n.tr("appearanceIntro.recommended"))
                                        .font(.system(size: 10, weight: .medium))
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .foregroundStyle(intro.selection.ink(dark: palette.dark))
                                        .background(palette.accent.opacity(0.12), in: Capsule())
                                }
                            }
                            .font(.system(size: 12))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 39, alignment: .leading)
                    HStack(spacing: 12) {
                        ForEach(SettingsAccent.allCases, id: \.self) { swatch($0) }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(L10n.tr("appearanceIntro.chooseColor"))
                }
                .padding(.horizontal, 6).padding(.top, 22)
                HStack(spacing: 8) {
                    numberBadge(2)
                    Text(L10n.tr("appearanceIntro.chooseLayout"))
                        .font(.system(size: 14, weight: .medium))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                }
                .padding(.horizontal, 6).padding(.top, 13)
                layoutChooser.padding(.top, 8)
                ZStack {
                    // Reserve enough space for the longest hint in this language, so switching
                    // between layouts never moves the window or the confirmation button.
                    ForEach(QuickPanelPresentation.allCases, id: \.self) { mode in
                        Text(L10n.tr(mode.titleKey + ".hint"))
                            .opacity(intro.presentation == mode ? 1 : 0)
                            .accessibilityHidden(intro.presentation != mode)
                    }
                }
                .font(.system(size: 12.5)).foregroundStyle(palette.muted)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                .padding(.top, 9)

                HStack(spacing: 10) {
                    Text(L10n.tr("appearanceIntro.hint"))
                        .font(.callout).foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    actionButton(confirm: false)
                    actionButton(confirm: true)
                }
                .padding(.top, 25)
            }
            .padding(.horizontal, 31).padding(.top, 10).padding(.bottom, 23)
        }
        .frame(width: Self.width)
        .fixedSize(horizontal: true, vertical: true)
        .background(palette.surface.ignoresSafeArea())
        .environment(\.settingsPalette, palette)
        .environment(\.studioAccent, intro.selection)
        .tint(palette.accent)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: intro.selection)
        .animation(reduceMotion ? nil : .spring(duration: 0.39, bounce: 0.16), value: intro.presentation)
    }

    private func numberBadge(_ number: Int) -> some View {
        Text(verbatim: String(number))
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .foregroundStyle(intro.selection.ink(dark: scheme == .dark))
            .frame(width: 20, height: 20)
            .background(intro.selection.color.opacity(scheme == .dark ? 0.18 : 0.11), in: Circle())
            .accessibilityHidden(true)
    }

    private func actionButton(confirm: Bool) -> some View {
        Button {
            onFinish(confirm)
        } label: {
            Text(L10n.tr(confirm ? "appearanceIntro.confirm" : "appearanceIntro.later"))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(confirm ? Color.white : Color.primary)
                .padding(.horizontal, 17)
                .frame(minWidth: 92, minHeight: 35)
                .contentShape(Capsule())
        }
        .buttonStyle(StudioPress())
        .background {
            if confirm {
                Capsule().fill(LinearGradient(colors: [intro.selection.color, intro.selection.ink(dark: false)],
                                               startPoint: .top, endPoint: .bottom))
                    .shadow(color: intro.selection.color.opacity(0.22), radius: 5, y: 2)
            } else {
                Capsule().fill(.primary.opacity(0.065))
                    .modifier(GlassSurface(shape: Capsule()))
            }
        }
        .keyboardShortcut(confirm ? .defaultAction : .cancelAction)
        .fixedSize()
    }

    private var layoutChooser: some View {
        HStack(spacing: 4) {
            ForEach(QuickPanelPresentation.allCases, id: \.self) { mode in
                let current = intro.presentation == mode
                Button {
                    intro.presentation = mode
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: mode.symbol).font(.system(size: 15))
                        Text(L10n.tr(mode.titleKey))
                            .font(.system(size: 13, weight: .medium))
                            .multilineTextAlignment(.center)
                        if mode == .list {
                            Text(L10n.tr("appearanceIntro.new"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(intro.selection.ink(dark: scheme == .dark))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(intro.selection.color.opacity(0.12), in: Capsule())
                        }
                    }
                    .foregroundStyle(current ? intro.selection.ink(dark: scheme == .dark) : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .contentShape(Capsule())
                    .background {
                        if current {
                            Capsule().fill(intro.selection.color.opacity(scheme == .dark ? 0.21 : 0.14))
                                .matchedGeometryEffect(id: "layout", in: selection)
                        }
                    }
                }
                .buttonStyle(StudioPress())
                .accessibilityLabel(L10n.tr(mode.titleKey))
                .accessibilityHint(L10n.tr(mode.titleKey + ".hint"))
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.primary.opacity(0.047), in: Capsule())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("appearanceIntro.chooseLayout"))
    }

    private func swatch(_ choice: SettingsAccent) -> some View {
        let selected = choice == intro.selection
        let label = L10n.tr("settings.accent." + choice.rawValue)
        let recommended = L10n.tr("appearanceIntro.recommended")
        return Button {
            intro.selection = choice
        } label: {
            AccentSwatch(choice: choice)
                .frame(width: 29, height: 29)
                .overlay(Circle().strokeBorder(.white.opacity(0.23), lineWidth: 0.8))
                .overlay {
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold)).foregroundStyle(choice == .nativeClear ? Color.primary : .white)
                            .transition(.opacity.combined(with: .scale))
                    }
                }
                .padding(4)
                .overlay {
                    if selected {
                        Circle().strokeBorder(choice.color, lineWidth: 2)
                            .matchedGeometryEffect(id: "accent", in: selection)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(StudioPress())
        .modifier(StudioHover(lift: 1, zoom: 1.04))
        .accessibilityLabel(choice == .orange ? label + ", " + recommended : label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }
}

struct AppearanceGuideButton: View {
    var body: some View {
        Button {
            AppearanceIntro.shared.showFromSettings()
        } label: {
            Label(L10n.tr("appearanceIntro.reopen"), systemImage: "paintpalette")
                .font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(.link)
    }
}
