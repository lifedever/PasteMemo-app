import SwiftUI
import CoreImage.CIFilterBuiltins

enum MobileAppOffer: Equatable {
    case preview
    case download(URL)

    static var current: Self {
        if let string = Bundle.main.object(forInfoDictionaryKey: "PasteMemoMobileDownloadURL") as? String,
           let url = URL(string: string) {
            return .download(url)
        }
        return .preview
    }

    var url: URL {
        switch self {
        case .preview: URL(string: "https://www.lifedever.com/PasteMemo/")!
        case .download(let link): link
        }
    }

    var caption: String { self == .preview ? "about.website" : "devices.download" }
    var instructions: String { self == .preview ? "devices.preview" : "devices.install" }
}

@MainActor enum DeviceQRCode {
    private static let context = CIContext()

    static func image(_ payload: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let image = context.createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width / 8, height: image.height / 8))
    }
}

struct MobileAppBanner: View {
    let offer: MobileAppOffer
    @Environment(\.settingsPalette) private var palette
    @Environment(\.settingsLayout) private var layout
    private static let icon = Bundle.pasteMemoResources.url(forResource: "AppIcon", withExtension: "icns",
        subdirectory: "Resources").flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        let narrow = layout.content < 460
        let flow: AnyLayout = narrow ? AnyLayout(VStackLayout(spacing: 15)) :
            AnyLayout(HStackLayout(spacing: 22))
        flow {
            VStack(alignment: narrow ? .center : .leading, spacing: 9) {
                if let icon = Self.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .frame(width: 62, height: 62)
                        .padding(.leading, narrow ? 0 : -5)
                        .accessibilityHidden(true)
                }
                Text(verbatim: "PasteMemo · iPhone").font(.system(size: 22, weight: .bold, design: .rounded))
                Text(L10n.tr("devices.features")).font(.body)
                Text(L10n.tr(offer.instructions)).font(.callout).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(narrow ? .center : .leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: narrow ? .center : .leading)
            Link(destination: offer.url) {
                VStack(spacing: 10) {
                    if let image = DeviceQRCode.image(offer.url.absoluteString) {
                        Image(nsImage: image).interpolation(.none).resizable()
                            .frame(width: image.size.width * 3, height: image.size.height * 3)
                            .padding(12).background(.white, in: .rect(cornerRadius: 13))
                            .shadow(color: .black.opacity(0.08), radius: 6, y: 3)
                    }
                    Label(L10n.tr(offer.caption), systemImage: "arrow.up.right")
                        .font(.callout.weight(.semibold)).foregroundStyle(palette.accent)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.tr(offer.caption))
        }
        .padding(.vertical, 20).padding(.horizontal, 24)
        .background(LinearGradient(colors: [palette.accent.opacity(0.13), palette.accent.opacity(0.025)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: .rect(cornerRadius: 15))
        .settingsCard()
    }
}
