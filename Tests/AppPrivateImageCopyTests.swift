import AppKit
import Foundation
import Testing
import CoreGraphics
import ImageIO
@testable import PasteMemo

@Suite("isAppPrivateImageCopy")
@MainActor
struct AppPrivateImageCopyTests {
    private let home = "/Users/me"

    private func isPrivate(_ path: String, declaresImage: Bool = true) -> Bool {
        ClipboardManager.isAppPrivateImageCopy(filePaths: [path], declaresImage: declaresImage, homeDirectory: home)
    }

    @Test("Photo copied from Photos")
    func photosLibrary() {
        #expect(isPrivate("/Users/me/Pictures/Photos Library.photoslibrary/resources/renders/3/3423B1B8_1_201_a.jpeg"))
    }

    @Test("Library in another location / renamed, extension case-insensitive")
    func customLibrary() {
        #expect(isPrivate("/Volumes/Disk/Family.PhotosLibrary/originals/A/IMG_0001.heic"))
    }

    @Test("WeChat chat image in its container temp folder")
    func weChat() {
        #expect(isPrivate("/Users/me/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files/wxid/temp/RWTemp/2026-10/9e20/c14c.png"))
    }

    @Test("Other app-private and temp locations")
    func otherPrivateLocations() {
        #expect(isPrivate("/Users/me/Library/Application Support/CleanShot/media/shot.png"))
        #expect(isPrivate("/Users/me/Library/Caches/com.example/img.jpg"))
        #expect(isPrivate("/Users/me/Library/Group Containers/group.com.example/img.webp"))
        #expect(isPrivate("/private/var/folders/xy/T/img.png"))
        #expect(isPrivate("/tmp/img.png"))
    }

    @Test("User-managed folders keep the path")
    func userManaged() {
        #expect(!isPrivate("/Users/me/Pictures/截图/shot.png"))
        #expect(!isPrivate("/Users/me/Downloads/photo.jpeg"))
        #expect(!isPrivate("/Users/me/Library/Mobile Documents/com~apple~CloudDocs/photo.jpeg"))
        #expect(!isPrivate("/Users/me/Library/CloudStorage/Dropbox/photo.jpeg"))
    }

    @Test("No declared image (Finder only declares the icon) keeps the path")
    func noDeclaredImage() {
        #expect(!isPrivate("/Users/me/Library/Containers/com.tencent.xinWeChat/Data/img.png", declaresImage: false))
    }

    @Test("Multiple files aren't the single-image case (they go through appPrivateImagesClip)")
    func multipleFiles() {
        let path = "/Users/me/Pictures/Photos Library.photoslibrary/resources/renders/3/a.jpeg"
        #expect(!ClipboardManager.isAppPrivateImageCopy(filePaths: [path, path], declaresImage: true, homeDirectory: home))
    }

    @Test("A video with a poster frame on the pasteboard stays a video")
    func video() {
        #expect(!isPrivate("/Users/me/Pictures/Photos Library.photoslibrary/originals/A/IMG_0002.mov"))
    }

    @Test("GIF keeps the path so it still pastes animated")
    func gif() {
        #expect(!isPrivate("/Users/me/Library/Containers/com.tencent.xinWeChat/Data/sticker.gif"))
    }

    @Test("Copying the library package itself in Finder is a normal file copy")
    func libraryPackageItself() {
        #expect(!isPrivate("/Users/me/Pictures/Photos Library.photoslibrary"))
    }
}

/// An 8×8 grey image encoded as `uti`.
private func encodedTestImage(_ uti: String) throws -> Data {
    let pixels = Data([UInt8](repeating: 0x80, count: 8 * 8 * 4))
    let provider = try #require(CGDataProvider(data: pixels as CFData))
    let image = try #require(CGImage(
        width: 8, height: 8, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 8 * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
    ))
    let buffer = NSMutableData()
    let destination = try #require(CGImageDestinationCreateWithData(buffer, uti as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return buffer as Data
}

@Suite("isCompleteImage")
struct CompleteImageTests {
    @Test("Complete JPEG / PNG / TIFF pass", arguments: ["public.jpeg", "public.png", "public.tiff"])
    func complete(uti: String) throws {
        #expect(ClipboardManager.isCompleteImage(try encodedTestImage(uti)))
    }

    @Test("Half-written JPEG / PNG are rejected even though ImageIO reads their header",
          arguments: ["public.jpeg", "public.png"])
    func truncated(uti: String) throws {
        let data = try encodedTestImage(uti)
        let half = data.prefix(data.count / 2)
        #expect(CGImageSourceCreateWithData(half as CFData, nil) != nil)
        #expect(!ClipboardManager.isCompleteImage(half))
    }

    @Test("Empty or non-image bytes are rejected")
    func garbage() {
        #expect(!ClipboardManager.isCompleteImage(Data()))
        #expect(!ClipboardManager.isCompleteImage(Data("not an image".utf8)))
    }
}

/// Several photos copied at once in Photos: one pasteboard item per photo, each with a file URL
/// into the (unreadable) library and the photo's bytes.
@Suite("appPrivateImagesClip")
@MainActor
struct AppPrivateImagesClipTests {
    private let home = "/Users/me"
    private let library = "/Users/me/Pictures/Photos Library.photoslibrary/resources/renders/4/"

    private func pasteboard(_ entries: [(path: String, type: String?, data: Data?)]) -> NSPasteboard {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("pastememo-test-photos-\(UUID().uuidString)"))
        pasteboard.clearContents()
        let items = entries.map { entry in
            let item = NSPasteboardItem()
            item.setString(URL(fileURLWithPath: entry.path).absoluteString, forType: .fileURL)
            if let type = entry.type, let data = entry.data {
                item.setData(data, forType: NSPasteboard.PasteboardType(type))
            }
            return item
        }
        pasteboard.writeObjects(items)
        return pasteboard
    }

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("owned-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(directory)
    }

    @Test("Each photo's bytes land in a folder the clip owns; names keep the photo, extension follows the bytes")
    func keepsEveryPhoto() throws {
        let jpeg = try encodedTestImage("public.jpeg")
        let png = try encodedTestImage("public.png")
        let board = pasteboard([
            (library + "47467FE2_1_201_a.heic", "public.jpeg", jpeg),
            (library + "47CF5C9B_1_201_a.heic", "public.png", png),
        ])
        try withDirectory { directory in
            let clip = try #require(ClipboardManager.appPrivateImagesClip(
                fileCount: 2, from: board, sourceApp: "Photos", directory: directory, homeDirectory: home
            ))
            #expect(clip.contentType == .image)
            #expect(clip.imageData != nil)
            let paths = clip.content.components(separatedBy: "\n")
            #expect(paths.map { URL(fileURLWithPath: $0).lastPathComponent }
                    == ["47467FE2_1_201_a.jpg", "47CF5C9B_1_201_a.png"])
            #expect(paths.allSatisfy { $0.hasPrefix(directory.path + "/") })
            #expect(FileManager.default.contents(atPath: paths[0]) == jpeg)
            #expect(FileManager.default.contents(atPath: paths[1]) == png)
        }
    }

    @Test("Copying the same photos again gives the same files, so the clip dedups")
    func sameCopySamePaths() throws {
        let jpeg = try encodedTestImage("public.jpeg")
        let entries: [(path: String, type: String?, data: Data?)] = [
            (library + "a.heic", "public.jpeg", jpeg), (library + "b.heic", "public.jpeg", jpeg),
        ]
        try withDirectory { directory in
            let first = ClipboardManager.appPrivateImagesClip(
                fileCount: 2, from: pasteboard(entries), sourceApp: nil, directory: directory, homeDirectory: home
            )
            let second = ClipboardManager.appPrivateImagesClip(
                fileCount: 2, from: pasteboard(entries), sourceApp: nil, directory: directory, homeDirectory: home
            )
            #expect(first?.content != nil)
            #expect(first?.content == second?.content)
        }
    }

    @Test("Same file name twice doesn't overwrite one with the other")
    func nameClash() throws {
        let jpeg = try encodedTestImage("public.jpeg")
        let png = try encodedTestImage("public.png")
        try withDirectory { directory in
            let paths = try #require(ClipboardManager.writeOwnedImageCopies(
                sourcePaths: [library + "1/x.jpg", library + "2/x.jpg", library + "3/X.png"],
                into: directory, data: { [jpeg, jpeg, png][$0] }
            ))
            #expect(paths.map { URL(fileURLWithPath: $0).lastPathComponent } == ["x.jpg", "x 2.jpg", "X.png"])
        }
    }

    @Test("Keeps the paths when an item doesn't declare image bytes (Finder copy)")
    func undeclared() throws {
        let jpeg = try encodedTestImage("public.jpeg")
        let board = pasteboard([(library + "a.heic", "public.jpeg", jpeg), (library + "b.heic", nil, nil)])
        try withDirectory { directory in
            #expect(ClipboardManager.appPrivateImagesClip(
                fileCount: 2, from: board, sourceApp: nil, directory: directory, homeDirectory: home
            ) == nil)
            let written = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            #expect(written.isEmpty)
        }
    }

    @Test("Too many photos keep their paths rather than freezing the app reading them all")
    func tooMany() throws {
        let jpeg = try encodedTestImage("public.jpeg")
        let count = ClipboardManager.MAX_APP_PRIVATE_IMAGES + 1
        let board = pasteboard((0..<count).map { (library + "\($0).heic", "public.jpeg", jpeg) })
        try withDirectory { directory in
            #expect(ClipboardManager.appPrivateImagesClip(
                fileCount: count, from: board, sourceApp: nil, directory: directory, homeDirectory: home
            ) == nil)
        }
    }

    @Test("Keeps the paths for user-managed files, videos, and a single file")
    func notApplicable() throws {
        let jpeg = try encodedTestImage("public.jpeg")
        try withDirectory { directory in
            let cases: [[(path: String, type: String?, data: Data?)]] = [
                [(library + "a.heic", "public.jpeg", jpeg), ("/Users/me/Pictures/b.jpg", "public.jpeg", jpeg)],
                [(library + "a.heic", "public.jpeg", jpeg), (library + "b.mov", "public.jpeg", jpeg)],
                [(library + "a.heic", "public.jpeg", jpeg)],
            ]
            for entries in cases {
                #expect(ClipboardManager.appPrivateImagesClip(
                    fileCount: entries.count, from: pasteboard(entries), sourceApp: nil,
                    directory: directory, homeDirectory: home
                ) == nil)
            }
        }
    }
}
