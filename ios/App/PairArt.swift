import SwiftUI

struct PairArt: View {
    let accent: MobileAccent
    var body: some View {
        ZStack {
            let (light, mid, _) = accent.paper
            Ellipse().fill(RadialGradient(colors: [light.opacity(0.29), .clear],
                                         center: .center, startRadius: 0, endRadius: 150))
            ForEach([112, 153, 196], id: \.self) { diameter in
                Circle().stroke(mid.opacity(0.2), lineWidth: 0.8)
                    .frame(width: CGFloat(diameter), height: CGFloat(diameter))
            }
            HStack(spacing: 22) {
                DeviceArt(phone: false).scaleEffect(1.82).frame(width: 105, height: 88)
                Image(systemName: "arrow.left.arrow.right").font(.title3.bold()).foregroundStyle(.tint)
                DeviceArt(phone: true).scaleEffect(1.9).frame(width: 49, height: 88)
            }.shadow(color: mid.opacity(0.19), radius: 7, y: 6)
        }.frame(maxWidth: .infinity).frame(height: 198).accessibilityHidden(true)
    }
}

struct Viewfinder<Camera: View>: View {
    let accent: MobileAccent
    @ViewBuilder let camera: () -> Camera
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweeping = false

    var body: some View {
        Color.black.aspectRatio(1, contentMode: .fit)
            .overlay { camera() }
            .overlay {
                GeometryReader { geo in
                    let side = geo.size.width
                    let light = accent.paper.0
                    let color = accent == .nativeClear ? Color.white : light
                    let line = LinearGradient(colors: [.clear, color, color, .clear], startPoint: .leading, endPoint: .trailing)
                    RoundedRectangle(cornerRadius: 32).strokeBorder(.black.opacity(0.3), lineWidth: 22)
                    ForEach(0..<4, id: \.self) { n in
                        Path { p in
                            p.move(to: CGPoint(x: 59, y: 22))
                            p.addLine(to: CGPoint(x: 39, y: 22))
                            p.addQuadCurve(to: CGPoint(x: 22, y: 39), control: CGPoint(x: 22, y: 22))
                            p.addLine(to: CGPoint(x: 22, y: 59))
                        }.stroke(color, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                            .rotationEffect(.degrees(Double(n) * 90))
                    }
                    Rectangle().fill(line).frame(width: max(0, side - 54), height: 2)
                        .shadow(color: color, radius: 5)
                        .position(x: side / 2, y: reduceMotion ? side / 2 : (sweeping ? side - 47 : 47))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 2.2).repeatForever(), value: sweeping)
                        .onAppear { sweeping = true }
                }.allowsHitTesting(false)
            }
            .clipShape(.rect(cornerRadius: 32))
    }
}
