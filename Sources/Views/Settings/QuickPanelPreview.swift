import SwiftUI

/// The illustration has a fixed design space; resizing scales text, padding and
/// corners together. Its selection never accesses the real clipboard.
struct QuickPanelPreview: View {
    @Environment(\.settingsPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: Sample = .photo
    let shelf: Bool
    let top: Bool
    let animate: Bool
    var includeSettings = false

    private enum Sample: CaseIterable {
        case photo, text, link, color

        @MainActor var title: String {
            switch self {
            case .photo: L10n.tr("settings.sample.photo")
            case .text: L10n.tr("settings.sample.text")
            case .link: "PasteMemo"
            case .color: "#FF712E"
            }
        }

        var symbol: String {
            switch self {
            case .photo: "photo"
            case .text: "doc.text"
            case .link: "link"
            case .color: "chevron.left.forwardslash.chevron.right"
            }
        }
    }

    var body: some View {
        Color.clear.aspectRatio(2.52, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    let art: SettingsArtwork = palette.dark ? .desktopDark : .desktop
                    art.image.overlay {
                        ZStack {
                            if includeSettings {
                                SettingsMiniature(mode: palette.dark ? "dark" : "light")
                                    .frame(width: 322, height: 197)
                                    .offset(x: -135, y: -13)
                                window.scaleEffect(0.88).offset(x: 126, y: 14)
                            } else if shelf {
                                strip
                                    .id(top)
                                    .transition(.move(edge: top ? .top : .bottom))
                                    .frame(maxHeight: .infinity, alignment: top ? .top : .bottom)
                            } else {
                                window.transition(.opacity.combined(with: .offset(y: 6)).combined(with: .scale(scale: 0.987)))
                            }
                        }
                        .frame(width: 674, height: 674 / 2.52)
                        .font(.system(size: 11.5))
                        .buttonStyle(StudioPress())
                        .animation(animate && !reduceMotion ? .easeOut(duration: shelf ? 0.32 : 0.34) : nil, value: shelf)
                        .animation(animate && !reduceMotion ? .easeOut(duration: 0.32) : nil, value: top)
                        .scaleEffect(proxy.size.width / 674)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 17))
    }

    private var window: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                Text(L10n.tr("settings.sample.search"))
                Spacer()
            }
            .opacity(0.76)
            .padding(.horizontal, 16)
            .frame(height: 46)
            .overlay(alignment: .bottom) { palette.hairline.frame(height: 1) }
            HStack(spacing: 0) {
                VStack(spacing: 3.7) {
                    ForEach(Sample.allCases, id: \.self) { item in
                        if includeSettings {
                            sampleRow(item)
                        } else {
                            Button { selection = item } label: { sampleRow(item) }
                                .accessibilityAddTraits(selection == item ? .isSelected : [])
                        }
                    }
                }
                .padding(.horizontal, 6.7)
                .frame(width: 198.3)
                palette.hairline.frame(width: 1)
                detail.frame(maxWidth: .infinity, maxHeight: .infinity).padding(10)
            }
        }
        .padding(1)
        .frame(width: 391, height: 211.3)
        .background(panel(radius: 13.5))
    }

    private func sampleRow(_ item: Sample) -> some View {
        HStack(spacing: 5) {
            Image(systemName: item.symbol).frame(width: 14)
            Text(item.title)
            Spacer()
        }
        .padding(.horizontal, 7)
        .frame(height: 34.7)
        .fontWeight(selection == item ? .semibold : .regular)
        .foregroundStyle(palette.ink)
        .background(selection == item ? palette.accent.opacity(0.18) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    private var strip: some View {
        HStack(spacing: 8) {
            ForEach(Sample.allCases, id: \.self) { item in
                Button { selection = item } label: {
                    VStack(spacing: 5) {
                        if item == .photo {
                            photo.frame(width: 139, height: 54)
                        } else if item == .color {
                            Circle().fill(Color.pm(0xff712e)).frame(width: 27, height: 27)
                        } else {
                            Image(systemName: item.symbol).font(.system(size: 21))
                                .frame(height: 27).foregroundStyle(palette.accent)
                        }
                        Text(item.title).fontWeight(selection == item ? .semibold : .regular)
                    }
                    .frame(width: 155.25, height: 101)
                    .settingsChip(6)
                    .overlay {
                        if selection == item {
                            RoundedRectangle(cornerRadius: 7).stroke(palette.accent, lineWidth: 2).padding(-1)
                        }
                    }
                }
                .accessibilityAddTraits(selection == item ? .isSelected : [])
            }
        }
        .frame(width: 667, height: 123)
        .background(panel(radius: 11.5).padding(top ? .top : .bottom, -14))
    }

    private func panel(radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Color.pm(palette.dark ? 0x262637 : 0xfaf9fe).opacity(0.92))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(.white.opacity(palette.dark ? 0.2 : 0.44)))
            .shadow(color: Color.pm(0x181834).opacity(0.31), radius: 15, y: 14)
            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
    }

    private var photo: some View {
        Color.clear.overlay { SettingsArtwork.vista.image.scaledToFill() }
            .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    @ViewBuilder private var detail: some View {
        if selection == .photo {
            photo
        } else {
            VStack(spacing: 5) {
                if selection == .color {
                    Circle().fill(Color.pm(0xff712e)).frame(width: 40, height: 40)
                } else if selection == .link {
                    Image(systemName: "link")
                }
                Text(selection.title).fontWeight(.medium)
            }
        }
    }
}
