import SwiftUI

/// Coordinates are in the unrotated photo (119 × 88 pt). The bundled PNG
/// includes a -9° tilt, the white border and the original 324 × 198 canvas.
enum BannerPhoto {
    static let example = CGPoint(x: 58, y: 38)
    static func clamp(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(118.75, max(0, p.x)), y: min(87.75, max(0, p.y)))
    }

    static func sourcePoint(_ point: CGPoint) -> CGPoint {
        let p = clamp(point)
        let angle = -Double.pi / 20
        let x = p.x - 59.5, y = p.y - 49
        return CGPoint(x: 77.5 + x * cos(angle) - y * sin(angle),
                       y: 107 + x * sin(angle) + y * cos(angle))
    }

    @MainActor private static let bitmap = SettingsArtwork.photo.url
        .flatMap { NSImage(contentsOf: $0) }?.representations.first as? NSBitmapImageRep

    @MainActor static func sample(_ point: CGPoint) -> Int? {
        let p = sourcePoint(point)
        guard let bitmap, let c = bitmap.colorAt(x: Int(p.x * CGFloat(bitmap.pixelsWide) / 324),
                                                y: Int(p.y * CGFloat(bitmap.pixelsHigh) / 198))?
            .usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
    }
}

struct BannerIllustration: View {
    let enabled: Bool
    @Environment(\.studioAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var pointer: UnitPoint?
    @State private var point = BannerPhoto.example
    @State private var inspecting = false
    @FocusState private var focused: Bool

    private var active: Bool { enabled && !reduce && pointer != nil }
    private var lens: Bool { enabled && inspecting }
    private var spread: Animation? {
        reduce ? nil : .timingCurve(0.2, 0.85, 0.17, 1.16, duration: 0.55)
    }

    var body: some View {
        ZStack {
            folder
            SettingsArtwork.memo.image
                .rotationEffect(.degrees(enabled ? (active ? 2 : 0) : -6), anchor: UnitPoint(x: 0.586, y: 0.515))
                .offset(x: enabled ? (active ? 2 : 0) : -15, y: active ? 1 : 0)
                .allowsHitTesting(false)
            photograph
            SettingsArtwork.clip.image
                .rotationEffect(.degrees(enabled ? (active ? 2 : 0) : -8), anchor: UnitPoint(x: 0.687, y: 0.258))
                .offset(x: enabled ? (active ? 4 : 0) : -20, y: active ? 2 : 0)
                .allowsHitTesting(false)
            BannerSwatch(pointer: active ? pointer : nil, point: point, inspecting: lens, enabled: enabled)
                .position(x: 252, y: 130)
                .allowsHitTesting(false)
        }
        .saturation(enabled ? 1 : 0.35)
        .animation(spread, value: active)
        .animation(spread, value: enabled)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            if case .active(let p) = phase, enabled && !reduce {
                pointer = UnitPoint(x: p.x / 324, y: p.y / 198)
            } else {
                pointer = nil
            }
        }
        .onChange(of: enabled) { if !enabled { pointer = nil; inspecting = false } }
    }

    private var folder: some View {
        let paper = accent.paper
        return RoundedRectangle(cornerRadius: 11)
            .fill(LinearGradient(colors: [.pm(paper.top), .pm(paper.middle), .pm(paper.bottom)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 133, height: 133)
            .background(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 9).fill(Color.pm(paper.tab))
                    .frame(width: 42, height: 22).offset(y: -8)
            }
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(.white.opacity(0.34)))
            .shadow(color: Color.pm(paper.bottom).opacity(0.23), radius: 8, y: 6)
            .rotationEffect(.degrees(enabled ? (active ? -18 : -14) : -5))
            .offset(x: enabled ? (active ? -3 : 0) : 35, y: active ? -5 : 0)
            .position(x: 131.5, y: 99.5)
            .allowsHitTesting(false)
    }

    private var photograph: some View {
        Button {
            if !inspecting { point = BannerPhoto.example }
            inspecting = true
        } label: {
            SunsetImage()
                .overlay(alignment: .topLeading) {
                    if lens {
                        Circle().strokeBorder(.white, lineWidth: 1.5).frame(width: 9, height: 9)
                            .shadow(radius: 1).position(point).allowsHitTesting(false)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let p):
                        if enabled { point = BannerPhoto.clamp(p); inspecting = true }
                    case .ended:
                        if !focused { inspecting = false }
                    }
                }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .focused($focused)
        .accessibilityLabel(L10n.tr("settings.sample.photo") + " · " + L10n.tr("type.color"))
        .accessibilityValue(lens ? BannerPhoto.sample(point).map { String(format: "#%06X", $0) } ?? "" : "")
        .onChange(of: focused) { inspecting = focused }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .escape]) { key in
            guard enabled && focused else { return .ignored }
            if key.key == .escape {
                guard inspecting else { return .ignored }
                inspecting = false
            } else {
                let dx: CGFloat = key.key == .leftArrow ? -3 : (key.key == .rightArrow ? 3 : 0)
                let dy: CGFloat = key.key == .upArrow ? -3 : (key.key == .downArrow ? 3 : 0)
                point = BannerPhoto.clamp(CGPoint(x: point.x + dx, y: point.y + dy))
                inspecting = true
            }
            return .handled
        }
        .padding(5).padding(.bottom, 10)
        .background {
            Color.white.opacity(0.43).modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: 10)))
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .rotation3DEffect(.degrees(active ? Double((pointer?.x ?? 0.5) * 10 - 5) : 0), axis: (0, 1, 0))
        .rotationEffect(.degrees(enabled ? (active ? -12 : -9) : -3))
        .offset(x: enabled ? (active ? -7 : 0) : 47, y: enabled ? (active ? -3 : 0) : 20)
        .position(x: 77.5, y: 107)
    }
}

/// Both the photo and its magnified region use the same image transform.
private struct SunsetImage: View {
    var body: some View {
        Color.clear.frame(width: 119, height: 88)
            .overlay {
                SettingsArtwork.photo.image.frame(width: 324, height: 198)
                    .offset(x: 84.5, y: -8)
                    .rotationEffect(.degrees(9))
                    .offset(y: 5)
            }
            .clipped()
    }
}

private struct BannerSwatch: View {
    let pointer: UnitPoint?
    let point: CGPoint
    let inspecting: Bool
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.accessibilityReduceTransparency) private var solid

    private var dots: some View {
        ZStack {
            dot(0xff9e80, 0xf45130).offset(y: pointer == nil ? -11 : -12.5)
            dot(0x9fdcff, 0x4388ed).offset(x: pointer == nil ? -12 : -13, y: pointer == nil ? 10 : 11)
            dot(0xffedaa, 0xf3b322).offset(x: pointer == nil ? 12 : 13, y: pointer == nil ? 10 : 11)
        }
        .compositingGroup()
        .opacity(inspecting ? 0 : 1)
        .animation(reduce ? nil : .easeOut(duration: 0.12), value: inspecting)
        .scaleEffect(inspecting && !reduce ? 0.22 : 1)
        .animation(reduce ? nil : .easeOut(duration: 0.28), value: inspecting)
    }

    private func dot(_ start: Int, _ end: Int) -> some View {
        Circle().fill(RadialGradient(colors: [.pm(start), .pm(end)], center: UnitPoint(x: 0.4, y: 0.12),
                                     startRadius: 0, endRadius: 26))
            .frame(width: 32, height: 32).blendMode(.multiply)
    }

    private var sample: some View {
        let rgb = BannerPhoto.sample(point)
        let color = rgb.map(Color.pm) ?? .clear
        return VStack(spacing: 2) {
            color.frame(width: 68, height: 47)
                .overlay {
                    SunsetImage()
                        .offset(x: 59.5 - point.x, y: 44 - point.y)
                        .scaleEffect(2)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(Circle().strokeBorder(.white, lineWidth: 1).frame(width: 8, height: 8).shadow(radius: 1))
            HStack(spacing: 4) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(verbatim: rgb.map { String(format: "#%06X", $0) } ?? "")
                    .font(.system(size: 8, weight: .semibold, design: .monospaced))
            }
        }
        .opacity(inspecting ? 1 : 0)
        .animation(reduce ? nil : (inspecting ? .easeOut(duration: 0.17).delay(0.07) : .easeOut(duration: 0.12)), value: inspecting)
        .scaleEffect(inspecting || reduce ? 1 : 0.7)
        .animation(reduce ? nil : (inspecting ? .timingCurve(0.18, 0.77, 0.22, 1.23, duration: 0.34)
                                   : .easeOut(duration: 0.22)), value: inspecting)
    }

    var body: some View {
        let p = pointer ?? .center
        let track = pointer != nil && !inspecting
        let shape = RoundedRectangle(cornerRadius: inspecting ? 14 : 19)
        ZStack {
            dots
            sample
        }
        .frame(width: 76, height: 72)
        .background {
            if solid {
                shape.fill(.background)
            } else {
                Color.clear.modifier(GlassSurface(shape: shape))
                shape.fill(RadialGradient(colors: [.white.opacity(0.53), .white.opacity(0.09)],
                                          center: p, startRadius: 0, endRadius: 67))
            }
        }
        .overlay(shape.strokeBorder(.white.opacity(0.56), lineWidth: 0.75))
        .scaleEffect(inspecting ? 1.36 : 1)
        .rotationEffect(.degrees(inspecting ? 0 : (enabled ? (track ? 9 : 14) : 6)))
        .animation(reduce ? nil : .timingCurve(0.2, 0.85, 0.17, 1.14, duration: 0.54), value: track)
        .rotationEffect(.degrees(track ? 14 * p.x - 7 : 0))
        .animation(reduce ? nil : .easeOut(duration: 0.5), value: pointer)
        .offset(x: !enabled ? -44 : (inspecting ? -16 : (track ? 55 * p.x - 46 : 0)),
                y: !enabled ? 10 : (inspecting ? -17 : (track ? 22 * p.y - 15 : 0)))
        .animation(reduce ? nil : .timingCurve(0.2, 0.8, 0.21, 1, duration: 0.42), value: pointer)
        .animation(reduce ? nil : .snappy(duration: 0.35), value: inspecting)
        .accessibilityHidden(true)
    }
}
