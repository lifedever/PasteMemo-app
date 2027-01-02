import Foundation
import ImageIO
import Testing

@Test func mobileIconHasFullBleedArtwork() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let file = root.appending(path: "ios/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
    let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    #expect(image.width == 1024)
    #expect(image.height == 1024)
    #expect([.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo))
    // The OS applies the mask. The light background should extend into all four corners.
    var buffer = [UInt8](repeating: 0, count: 4)
    for x in [0, 1023] {
        for y in [0, 1023] {
            let corner = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
            try buffer.withUnsafeMutableBytes { bytes in
                let context = try #require(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(corner, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            }
            #expect(buffer[3] == 255)
            #expect(buffer.prefix(3).allSatisfy { $0 > 0 })
        }
    }
}
