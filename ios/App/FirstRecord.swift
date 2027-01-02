import SwiftUI

extension View {
    @ViewBuilder func memoGlass() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular, in: Capsule()).shadow(color: .black.opacity(0.055), radius: 6, y: 2)
        } else {
            background(.regularMaterial, in: Capsule())
        }
    }
}

// Coordinates follow the 200 × 170 vector artwork in the approved design.
struct FirstRecord: View {
    @AppStorage("settingsAccent") private var accent = MobileAccent.orange
    @ScaledMetric(relativeTo: .title2) private var headingSize = 23.5
    let paste: () -> Void
    let pair: () -> Void
    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 0) {
                    artwork.frame(width: 200, height: 170).scaleEffect(0.86)
                    Text("first.title").font(.system(size: headingSize, weight: .bold)).padding(.top, 5)
                    VStack(spacing: 5) {
                        Text("first.line")
                        Text("first.share")
                    }.font(.subheadline).foregroundStyle(Color(uiColor: .secondaryLabel))
                        .multilineTextAlignment(.center).padding(.top, 13)
                    Button(action: paste) {
                        Label("paste.save", systemImage: "list.clipboard")
                            .font(.callout.weight(.semibold)).padding(.horizontal, 22)
                            .frame(minWidth: 140, minHeight: 46).contentShape(Capsule())
                    }.memoGlass().padding(.top, 28)
                    Button(action: pair) {
                        Label("pair", systemImage: "laptopcomputer")
                            .font(.callout.weight(.semibold)).padding(.horizontal, 22)
                            .frame(minWidth: 140, minHeight: 46)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }.buttonStyle(.plain).padding(.top, 12)
                }.padding(.horizontal, 20).padding(.bottom, 24)
                    .frame(maxWidth: .infinity, minHeight: space.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private var artwork: some View {
        let (top, mid, bottom) = accent.paper
        return ZStack(alignment: .topLeading) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 23)
                    .fill(LinearGradient(colors: [top, bottom], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 101, height: 127).offset(x: 43, y: 23)
                RoundedRectangle(cornerRadius: 15).fill(Color(white: 0.98))
                    .frame(width: 83, height: 105).offset(x: 52, y: 35)
                RoundedRectangle(cornerRadius: 10).fill(mid).stroke(top, lineWidth: 2)
                    .frame(width: 42, height: 23).offset(x: 72, y: 16)
                Circle().fill(.white).frame(width: 7, height: 7).offset(x: 89.5, y: 19.5)
            }.frame(width: 200, height: 170, alignment: .topLeading)
                .rotationEffect(.degrees(-10)).shadow(color: bottom.opacity(0.22), radius: 6, y: 6)
            RoundedRectangle(cornerRadius: 17)
                .fill(LinearGradient(colors: [.white, Color(white: 0.975)], startPoint: .top, endPoint: .bottom))
                .stroke(Color(white: 0.87))
                .frame(width: 90, height: 88)
                .overlay(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach([41, 53, 27], id: \.self) { size in
                            Capsule().fill(accent.color).frame(width: CGFloat(size), height: 5)
                        }
                    }.offset(x: 16, y: 22.5)
                }.rotationEffect(.degrees(9)).shadow(color: bottom.opacity(0.22), radius: 6, y: 6)
                .offset(x: 71, y: 56)
            Image(systemName: "sparkle").font(.system(size: 35)).foregroundStyle(top).offset(x: 148, y: 15)
            Image(systemName: "sparkle").font(.system(size: 25)).foregroundStyle(top).offset(x: 12, y: 89)
        }
    }
}

struct DeviceArt: View {
    let phone: Bool
    var body: some View {
        ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: phone ? 5 : 3)
                .fill(LinearGradient(colors: phone ? [.blue, .indigo, .orange] : [.orange, .red, .indigo],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius: phone ? 5 : 3).stroke(.black.opacity(0.9), lineWidth: 2))
                .frame(width: phone ? 21 : 45, height: phone ? 41 : 29)
            if phone {
                Capsule().frame(width: 8, height: 3).padding(.top, 2)
            } else {
                Capsule().fill(.gray).frame(width: 55, height: 4).offset(y: 30)
            }
        }.frame(width: 60, height: 46).accessibilityHidden(true)
    }
}
