import SwiftUI

enum MobileAccent: String, CaseIterable {
    case orange, blue, purple, pink, teal, graphite, nativeClear

    var paper: (Color, Color, Color) {
        switch self {
        case .orange: (Color(rgb: 0xffac4d), Color(rgb: 0xf47b33), Color(rgb: 0xe5551b))
        case .blue: (Color(rgb: 0x77ccff), Color(rgb: 0x3089ef), Color(rgb: 0x135dce))
        case .purple: (Color(rgb: 0xbf9dfe), Color(rgb: 0x8967e4), Color(rgb: 0x5841c2))
        case .pink: (Color(rgb: 0xff9e95), Color(rgb: 0xe4587e), Color(rgb: 0xb23161))
        case .teal: (Color(rgb: 0x63d4bd), Color(rgb: 0x17a494), Color(rgb: 0x08766f))
        case .graphite: (Color(rgb: 0xa7aeba), Color(rgb: 0x777d8f), Color(rgb: 0x494d5a))
        case .nativeClear: (Color(rgb: 0xffffff), Color(rgb: 0x999999), Color(rgb: 0x545454))
        }
    }

    var color: Color {
        switch self {
        case .orange: Color(rgb: 0xf36a25)
        case .blue: Color(rgb: 0x147cf7)
        case .purple: Color(rgb: 0x745bea)
        case .pink: Color(rgb: 0xdd4576)
        case .teal: Color(rgb: 0x078c81)
        case .graphite: Color(rgb: 0x646776)
        case .nativeClear: Color(rgb: 0x707070)
        }
    }

    func ink(_ scheme: ColorScheme) -> Color {
        let night = scheme == .dark
        switch self {
        case .orange: return Color(rgb: night ? 0xffac4d : 0xba4505)
        case .blue: return Color(rgb: night ? 0x77ccff : 0x005ec7)
        case .purple: return Color(rgb: night ? 0xbf9dfe : 0x6742c8)
        case .pink: return Color(rgb: night ? 0xff9e95 : 0xb32860)
        case .teal: return Color(rgb: night ? 0x63d4bd : 0x067d76)
        case .graphite: return Color(rgb: night ? 0xa7aeba : 0x494c5f)
        case .nativeClear: return .primary
        }
    }
}

private extension Color {
    init(rgb: Int) {
        self.init(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                  blue: Double(rgb & 255) / 255)
    }
}

enum MobileTheme: String, CaseIterable {
    case system, light, dark
    var scheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}

struct MobileAppearance: View {
    @AppStorage("settingsAccent") var accent = MobileAccent.orange
    @AppStorage("appearanceMode") var theme = MobileTheme.system
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("theme").font(.headline)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 145 : 88))], spacing: 14) {
                    ForEach(MobileTheme.allCases, id: \.self) { mode in
                        Button { theme = mode } label: {
                            VStack(spacing: 10) {
                                ZStack(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: 17)
                                        .fill(accent.color.gradient)
                                    phone(false).mask(alignment: .leading) {
                                        Rectangle().frame(width: mode == .system ? 34 : (mode == .light ? 68 : 0))
                                    }
                                    phone(true).mask(alignment: .trailing) {
                                        Rectangle().frame(width: mode == .system ? 34 : (mode == .dark ? 68 : 0))
                                    }
                                }
                                .frame(height: 121)
                                .overlay(RoundedRectangle(cornerRadius: 21).inset(by: -4)
                                    .stroke(theme == mode ? accent.color : .clear, lineWidth: 2))
                                Text(LocalizedStringKey("theme." + mode.rawValue))
                                    .font(.subheadline).foregroundStyle(theme == mode ? accent.ink(scheme) : Color.primary)
                            }
                        }.buttonStyle(.plain).accessibilityAddTraits(theme == mode ? .isSelected : [])
                    }
                }.padding(.horizontal, 4)
                HStack {
                    Text("accent").font(.headline)
                    Spacer()
                    Text(LocalizedStringKey("accent." + accent.rawValue)).foregroundStyle(.secondary)
                }.padding(.top, 10)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 0)]) {
                    ForEach(MobileAccent.allCases, id: \.self) { item in
                        Button { accent = item } label: {
                            ZStack {
                                if item == .nativeClear {
                                    Circle().fill(.thinMaterial)
                                        .overlay(Circle().fill(LinearGradient(colors: [.white.opacity(0.5), .clear, .black.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing)))
                                        .overlay(Circle().stroke(.primary.opacity(0.28)))
                                } else { Circle().fill(item.color.gradient) }
                                if accent == item {
                                    Circle().inset(by: -4).stroke(item.color, lineWidth: 2)
                                    Image(systemName: "checkmark").bold().font(.footnote)
                                        .foregroundStyle(item == .nativeClear ? Color.primary : .white)
                                }
                            }.frame(width: 30, height: 30).frame(width: 44, height: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(Text(LocalizedStringKey("accent." + item.rawValue)))
                            .accessibilityAddTraits(item == accent ? .isSelected : [])
                    }
                }.padding(10).background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 22))
                Text("preview").font(.headline).padding(.top, 8)
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("preview.text")
                        HStack {
                            Image(systemName: "pin.fill").foregroundStyle(accent.ink(scheme))
                            Text("preview.notes").foregroundStyle(.secondary)
                        }.font(.footnote)
                    }
                    Divider()
                    HStack {
                        Image(systemName: "folder.fill").font(.largeTitle).foregroundStyle(.blue)
                        VStack(alignment: .leading) {
                            Text("preview.folder")
                            ProgressView(value: 0.625).tint(accent.color)
                            Text(verbatim: "80 / 128 GB").font(.footnote).foregroundStyle(.secondary)
                        }
                        Image(systemName: "pause.circle").font(.title2).foregroundStyle(accent.ink(scheme))
                    }
                    HStack {
                        ForEach(["send.files","receive.files"], id: \.self) { key in
                            Label(LocalizedStringKey(key), systemImage: key == "send.files" ? "square.and.arrow.up" : "square.and.arrow.down")
                                .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                                .foregroundStyle(accent.ink(scheme))
                                .background(Color(uiColor: .systemBackground), in: Capsule())
                        }
                    }
                }.padding().background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 22))
                Text("appearance.help").font(.footnote).foregroundStyle(.secondary)
            }.padding(20).frame(maxWidth: 560)
        }.navigationTitle("appearance").navigationBarTitleDisplayMode(.inline)
    }

    private func phone(_ dark: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Capsule().fill(.black).frame(width: 22, height: 5).frame(maxWidth: .infinity)
            Capsule().frame(width: 25, height: 6)
            Capsule().fill(accent.color).frame(height: 4)
            ForEach(0..<3, id: \.self) { _ in Capsule().fill(.gray.opacity(0.35)).frame(height: 4) }
            Capsule().fill(.gray.opacity(0.2)).frame(height: 9)
        }.padding(7).frame(width: 68, height: 104)
            .foregroundStyle(dark ? Color.white : .black)
            .background(dark ? Color.black : .white, in: .rect(topLeadingRadius: 14, topTrailingRadius: 14))
    }
}
