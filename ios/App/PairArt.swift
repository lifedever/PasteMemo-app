import SwiftUI

struct PairArt: View {
    enum Activity { case idle, finding, connecting, waiting }
    let accent: MobileAccent
    var activity: Activity = .idle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            let (light, mid, _) = accent.paper
            Ellipse().fill(RadialGradient(colors: [light.opacity(0.29), .clear],
                                         center: .center, startRadius: 0, endRadius: 150))
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { tick in
                let seconds = moving ? tick.date.timeIntervalSinceReferenceDate : 0
                ZStack {
                    rings(seconds, color: mid)
                    signal(seconds, color: accent.ink(scheme))
                }
            }.offset(x: 28)
            HStack(spacing: 0) {
                DeviceArt(phone: false).scaleEffect(1.82).frame(width: 105, height: 88)
                Color.clear.frame(width: 78, height: 1)
                DeviceArt(phone: true).scaleEffect(1.9).frame(width: 49, height: 88)
            }.shadow(color: mid.opacity(0.19), radius: 7, y: 6)
        }.frame(maxWidth: .infinity).frame(height: 198).accessibilityHidden(true)
    }

    private var moving: Bool { activity != .idle && !reduceMotion && scene == .active }

    private func rings(_ seconds: Double, color: Color) -> some View {
        ForEach(0..<3, id: \.self) { index in
            let search = moving && activity == .finding
            let progress = (seconds / 2.7 + Double(index) / 3).truncatingRemainder(dividingBy: 1)
            let diameter = search ? 40 + 158 * progress : 112 + 42 * Double(index)
            Circle().stroke(color.opacity(search ? 0.57 * sin(.pi * progress) : 0.2), lineWidth: search ? 1.6 : 0.8)
                .frame(width: diameter, height: diameter)
        }
    }

    @ViewBuilder private func signal(_ seconds: Double, color: Color) -> some View {
        ZStack {
            switch activity {
            case .idle:
                Image(systemName: "arrow.left.arrow.right")
            case .finding:
                Image(systemName: "antenna.radiowaves.left.and.right")
            case .connecting where moving:
                ForEach(0..<2, id: \.self) { lane in
                    let t = (seconds / 1.4 + 0.12 * Double(lane)).truncatingRemainder(dividingBy: 1)
                    let direction = lane == 0 ? 1.0 : -1.0
                    ZStack {
                        Capsule().fill(color.opacity(0.18)).frame(width: 54, height: 2)
                        Capsule().fill(color.gradient).frame(width: 13, height: 5)
                            .shadow(color: color.opacity(0.45), radius: 4)
                            .opacity(0.25 + 0.75 * sin(.pi * t)).offset(x: direction * (t - 0.5) * 54)
                    }.offset(y: -direction * 6)
                }
            case .connecting:
                Image(systemName: "arrow.left.arrow.right")
            case .waiting:
                Image(systemName: "clock")
                if moving {
                    Circle().trim(from: 0, to: 0.3)
                        .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .frame(width: 36, height: 36)
                        .rotationEffect(.degrees(seconds.truncatingRemainder(dividingBy: 2.4) * 150))
                }
            }
        }
        .font(.title3.bold()).foregroundStyle(color)
    }
}

struct Viewfinder<Camera: View>: View {
    let accent: MobileAccent
    @ViewBuilder let camera: () -> Camera
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scene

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
                    let moving = !reduceMotion && scene == .active
                    TimelineView(.animation(minimumInterval: 1 / 30, paused: !moving)) { tick in
                        let t = tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4.4)
                        let y = moving ? (side / 2 - 47) * sin(t * .pi / 2.2) : 0
                        Rectangle().fill(line).frame(width: max(0, side - 54), height: 2)
                            .shadow(color: color, radius: 5)
                            .position(x: side / 2, y: side / 2 + y)
                    }
                }.allowsHitTesting(false)
            }
            .clipShape(.rect(cornerRadius: 32))
    }
}
