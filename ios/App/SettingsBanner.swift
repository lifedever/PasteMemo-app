import SwiftUI

struct SettingsBanner: View {
    let hasMacs: Bool
    let name: String
    let accent: MobileAccent
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let colors = accent.paper
        Button(action: action) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: "PasteMemo")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                    Text(name).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    HStack(spacing: 5) {
                        Text(LocalizedStringKey(hasMacs ? "devices.switch" : "pair"))
                        Image(systemName: "chevron.forward").font(.caption2.bold())
                    }.font(.subheadline.weight(.semibold)).foregroundStyle(accent.ink(scheme))
                        .padding(.top, 13)
                }.layoutPriority(1)
                Spacer(minLength: 6)
                if !size.isAccessibilitySize {
                    screens.aspectRatio(1.38, contentMode: .fit)
                        .frame(maxWidth: 168).accessibilityHidden(true)
                }
            }
            .padding(.leading, 21).padding(.trailing, 10).padding(.vertical, 20)
            .frame(minHeight: 148)
            .background {
                ZStack {
                    Color(uiColor: .secondarySystemBackground)
                    LinearGradient(colors: [colors.0.opacity(0.08), colors.1.opacity(0.28)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    Circle().fill(colors.0.opacity(0.17)).frame(width: 260).offset(x: 130, y: 70)
                    Circle().stroke(.white.opacity(0.26), lineWidth: 1).frame(width: 285).offset(x: 130, y: 70)
                }
            }.clipShape(.rect(cornerRadius: 26))
        }.buttonStyle(.plain).accessibilityIdentifier("settings.banner")
    }

    private var screens: some View {
        GeometryReader { geo in
            let (light, mid, deep) = accent.paper
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.14))
                    .frame(width: 119, height: 79).offset(x: 22, y: 18)
                wallpaper.frame(width: 112, height: 72).clipShape(.rect(cornerRadius: 3))
                    .offset(x: 25.5, y: 21.5)
                Capsule().fill(Color(white: 0.14)).frame(width: 19, height: 5).offset(x: 72, y: 19)
                UnevenRoundedRectangle(bottomLeadingRadius: 7, bottomTrailingRadius: 7)
                    .fill(LinearGradient(colors: [.white, .gray], startPoint: .top, endPoint: .bottom))
                    .frame(width: 140, height: 7).offset(x: 11, y: 96)
                Capsule().fill(.gray).frame(width: 24, height: 2).offset(x: 69, y: 96)
                ZStack(alignment: .top) {
                    wallpaper.rotationEffect(.degrees(180)).frame(width: 36, height: 75)
                        .clipShape(.rect(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(.black, lineWidth: 2.5))
                        .overlay(RoundedRectangle(cornerRadius: 7.5).stroke(.gray, lineWidth: 0.6).padding(-1.4))
                    Capsule().fill(.black).frame(width: 12, height: 3).padding(.top, 2)
                }.rotationEffect(.degrees(8)).offset(x: 111, y: 37)
                ZStack {
                    RoundedRectangle(cornerRadius: 6).fill(deep).rotationEffect(.degrees(7))
                    RoundedRectangle(cornerRadius: 6).fill(light).rotationEffect(.degrees(3)).offset(y: 3)
                    RoundedRectangle(cornerRadius: 6).fill(.white).offset(y: 6)
                    Text(verbatim: "P").font(.system(size: 32, weight: .black, design: .rounded))
                        .foregroundStyle(LinearGradient(colors: [mid, deep], startPoint: .top, endPoint: .bottom))
                        .offset(y: 6)
                }.frame(width: 36, height: 42).rotationEffect(.degrees(-9)).offset(x: 8, y: 52)
            }
            .frame(width: 164, height: 119, alignment: .topLeading)
            .compositingGroup().shadow(color: deep.opacity(0.28), radius: 6, y: 6)
            .scaleEffect(geo.size.width / 164, anchor: .topLeading)
        }
    }

    private var wallpaper: some View {
        let (light, mid, deep) = accent.paper
        return GeometryReader { geo in
            ZStack {
                LinearGradient(colors: [light, mid, deep], startPoint: .topLeading, endPoint: .bottomTrailing)
                Ellipse().fill(.white.opacity(0.24))
                    .frame(width: geo.size.width * 1.6, height: geo.size.height)
                    .rotationEffect(.degrees(-32)).position(x: geo.size.width * 0.26, y: 0)
                Ellipse().fill(LinearGradient(colors: [deep, mid], startPoint: .leading, endPoint: .trailing))
                    .frame(width: geo.size.width * 1.6, height: geo.size.height)
                    .rotationEffect(.degrees(-32)).position(x: geo.size.width * 0.78, y: geo.size.height)
            }
        }
    }
}
