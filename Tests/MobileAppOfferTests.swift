import AppKit
import CoreImage
import Testing
@testable import PasteMemo

@MainActor struct MobileAppOfferTests {
    @Test func appAndTemporaryInvitationStayDistinct() throws {
        let store = try #require(URL(string: "https://example.org/ios"))
        let invitation = PairInvitation(Data(repeating: 7, count: 32))
        let download = MobileAppOffer.download(store)
        #expect(download.url == store)
        #expect(download.caption != MobileAppOffer.preview.caption)
        #expect(download.instructions != MobileAppOffer.preview.instructions)
        let detector = try #require(CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                               options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]))
        for offer in [MobileAppOffer.preview, download] {
            #expect(PairInvitation(payload: offer.url.absoluteString) == nil)
        }
        for value in [MobileAppOffer.preview.url.absoluteString, download.url.absoluteString, invitation.payload] {
            let image = try #require(DeviceQRCode.image(value))
            let source = try #require(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
            let area = CIImage(cgImage: source)
            let background = CIImage(color: .white).cropped(to: area.extent.insetBy(dx: -24, dy: -24))
            let codes = detector.features(in: area.composited(over: background)).compactMap { $0 as? CIQRCodeFeature }
            #expect(codes.first?.messageString == value)
        }
    }
}
