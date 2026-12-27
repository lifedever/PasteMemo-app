import AppKit
import AVFoundation
import CryptoKit
import ImageIO
import SwiftUI
import SwiftData
import UniformTypeIdentifiers

private let CLIPBOARD_POLL_INTERVAL: TimeInterval = 0.5
private let PASTE_SIMULATION_DELAY: Duration = .milliseconds(30)
/// Multi-paste pacing (`waitForTargetToCatchUp`): the pause before the second check, and the
/// most one accessibility request may wait on a busy target, in seconds.
private let TARGET_SETTLE_PAUSE: Duration = .milliseconds(100)
private let TARGET_CATCH_UP_TIMEOUT: Float = 5
/// Device-dependent modifier bit for the LEFT Command key (NX_DEVICELCMDKEYMASK).
/// `.maskCommand` alone is the abstract Command bit — native macOS apps honor it,
/// but remote-desktop / streaming clients (MS Remote Desktop, UU远程, issue #60)
/// translate the *specific physical key* to the remote side and read this
/// device-dependent bit instead; without it they see a bare `v`. OR this into the
/// flags on ⌘-bearing synthetic paste events. Real-device verified (also the fix
/// behind github.com/TermiT/Flycut#18 / Maccy #365). Shared with RelayPaster.
let DEVICE_LCMD_FLAG: UInt64 = 0x000008
/// Long edge of the thumbnail we generate for file-based image clips. Stored
/// in `imageData` for UI preview only; paste writes the original file URL so
/// target apps read full-resolution from disk. 1024 keeps the detail-view
/// preview sharp on Retina without storing the full original (which can be
/// hundreds of MB for RAW/TIFF). JPEG @ 0.85 typically lands at 200–800 KB
/// per clip — 1000 such clips ≈ 500 MB of blob storage, manageable.
private let FILE_THUMBNAIL_MAX_PIXELS: Int = 1024
/// Largest source-file size we'll re-read at paste time to provide image bytes
/// to targets that can't follow a file URL (Claude Code, Electron apps, Slack,
/// etc.). Beyond this, paste only delivers the file URL — file-savvy targets
/// still work, pixel-only targets get nothing rather than triggering OOM.
private let MAX_PASTE_FILE_BYTES: Int = 200 * 1024 * 1024

@MainActor
final class ClipboardManager: ObservableObject {
    static let shared = ClipboardManager()

    var lastChangeCount: Int = 0
    private var timer: Timer?
    var modelContainer: ModelContainer?

    private static let MONITORING_ENABLED_KEY = "clipboardMonitoringEnabled"

    @Published var isMonitoringEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isMonitoringEnabled, forKey: Self.MONITORING_ENABLED_KEY)
            applyMonitoringState()
        }
    }

    @Published private(set) var isTemporarilyPaused: Bool = false {
        didSet { applyMonitoringState() }
    }

    var isPaused: Bool { !isMonitoringEnabled || isTemporarilyPaused }

    /// Holds taken while deleting / restoring clips, so the capture timer (and the expiry
    /// sweep it drives) can't fire mid-transaction. Memory only: a crash or quit mid-delete
    /// must not leave monitoring switched off on the next launch, which is what pausing via
    /// the persisted user toggle did. Counted so overlapping holds release correctly, and
    /// kept out of `isPaused` so the UI keeps showing the user's own setting.
    private var bulkWriteHolds = 0

    // Track app switches to determine the real source app
    private var appBeforeSwitch: (name: String?, bundleID: String?) = (nil, nil)
    private var lastSwitchTime: Date = .distantPast
    private var appSwitchObserver: Any?
    private static let APP_SWITCH_THRESHOLD: TimeInterval = 1.0

    private init() {
        let stored = UserDefaults.standard.object(forKey: Self.MONITORING_ENABLED_KEY) as? Bool
        self.isMonitoringEnabled = stored ?? true

        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let current = UserDefaults.standard.object(forKey: Self.MONITORING_ENABLED_KEY) as? Bool ?? true
                if current != self.isMonitoringEnabled {
                    self.isMonitoringEnabled = current
                }
            }
        }
    }

    // MARK: - Monitoring

    func startMonitoring() {
        lastChangeCount = NSPasteboard.general.changeCount
        startAppSwitchTracking()
        timer = Timer.scheduledTimer(withTimeInterval: CLIPBOARD_POLL_INTERVAL, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkClipboard()
            }
        }
    }

    private func applyMonitoringState() {
        if isPaused || bulkWriteHolds > 0 {
            stopMonitoring()
        } else if timer == nil {
            startMonitoring()
        }
    }

    /// Stop capturing until the matching `endBulkWriteHold()`. See `bulkWriteHolds`.
    func beginBulkWriteHold() {
        bulkWriteHolds += 1
        applyMonitoringState()
    }

    func endBulkWriteHold() {
        guard bulkWriteHolds > 0 else { return }
        bulkWriteHolds -= 1
        applyMonitoringState()
    }

    var isHeldForBulkWrite: Bool { bulkWriteHolds > 0 }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        if let observer = appSwitchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appSwitchObserver = nil
        }
    }

    private func startAppSwitchTracking() {
        guard appSwitchObserver == nil else { return }
        appBeforeSwitch = frontmostAppInfo()
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let current = self.frontmostAppInfo()
                let currentBundleID = current.bundleID ?? ""
                let previousBundleID = self.appBeforeSwitch.bundleID ?? ""
                if currentBundleID != previousBundleID {
                    self.lastSwitchTime = Date()
                }
                self.appBeforeSwitch = current
            }
        }
    }

    func togglePause() {
        isMonitoringEnabled.toggle()
    }

    private func checkClipboard() {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != lastChangeCount else { return }
        lastChangeCount = pasteboard.changeCount
        // Defensive fallback: even if `lastChangeCount` was knocked out of sync by a
        // third-party clipboard manager writing between our setData and our baseline
        // update, the self-write marker still identifies this change as ours and we
        // skip capturing a duplicate history entry.
        if pasteboard.isPasteMemoWrite { return }
        captureAndSave()
    }

    // MARK: - Capture

    private func captureAndSave() {
        guard let container = modelContainer else { return }
        // Skip content marked as transient, concealed, or auto-generated (nspasteboard.org)
        // Also skip app-specific sensitive types (1Password, KeeWeb, TypeIt4Me)
        let pasteboardTypes = NSPasteboard.general.types ?? []
        let sensitiveTypes: [NSPasteboard.PasteboardType] = [
            .init("org.nspasteboard.TransientType"),
            .init("org.nspasteboard.ConcealedType"),
            .init("org.nspasteboard.AutoGeneratedType"),
            .init("de.petermaurer.TransientPasteboardType"),
            .init("com.agilebits.onepassword"),
            .init("net.antelle.keeweb"),
            .init("com.typeit4me.clipping")
        ]
        if pasteboardTypes.contains(where: { sensitiveTypes.contains($0) }) {
            return
        }
        // If an app switch happened very recently, the copy likely came from the previous app
        let appInfo: (name: String?, bundleID: String?)
        let smsBody = Self.smsBody(
            marker: NSPasteboard.general.string(forType: .smsCodeSource),
            pasteboardText: NSPasteboard.general.string(forType: .string),
            recent: recentSMSCode
        )
        let isSMSCodeWrite = smsBody != nil
        if isSMSCodeWrite {
            // SMS 验证码由 SMSCodeWatcher 写入,归因到「信息」App 而不是当前前台 App,
            // 侧栏来源过滤 / 自动化规则的 sourceApp 条件都按 com.apple.MobileSMS 命中。
            appInfo = (name: SMSCodeWatcher.messagesAppDisplayName(), bundleID: "com.apple.MobileSMS")
        } else if Date().timeIntervalSince(lastSwitchTime) < Self.APP_SWITCH_THRESHOLD,
           appBeforeSwitch.bundleID != nil {
            appInfo = appBeforeSwitch
        } else {
            appInfo = frontmostAppInfo()
        }
        if let bundleID = appInfo.bundleID, IgnoredAppsManager.shared.isIgnored(bundleID) { return }
        guard let newItem = captureCurrentClipboard(sourceApp: appInfo.name) else { return }
        // If this capture is discarded (duplicate / skip-capture / dedup-reuse) instead of
        // inserted, delete the original-bytes cache file it just wrote so it doesn't leak.
        var didInsert = false
        defer { if !didInsert { Self.deleteOriginalCacheFile(at: newItem.originalImageFilePath) } }
        newItem.sourceAppBundleID = appInfo.bundleID

        // 提取出的短信验证码不做敏感标记:内容只有码本身,整个功能就是为了让它
        // 可见可粘;8 位混合码会被高熵检测误伤成打码显示。
        newItem.isSensitive = isSMSCodeWrite ? false : SensitiveDetector.isSensitive(
            content: newItem.content, sourceAppBundleID: appInfo.bundleID, contentType: newItem.contentType
        )

        // 来自 MCP `clipboard_set` 写入时,SetClipboardTool 会把 clientInfo.name 当作 marker
        // 附加到 pasteboard(同 PasteMemoMarker 那种自定义 UTI 模式)。这里捞一下,把 AI Agent
        // 来源名持久化到 ClipItem.agentSource,后续侧栏 / 详情面板就能识别。
        if let agent = NSPasteboard.general.string(forType: .agentSource), !agent.isEmpty {
            newItem.agentSource = agent
        }

        // 短信验证码:marker 的值就是短信全文,存到 smsMessageText 供列表角标 +
        // 预览区「短信原文」使用(content 只有码本身)。
        if let smsBody, !smsBody.isEmpty {
            newItem.smsMessageText = smsBody
        }

        let context = container.mainContext

        // Apply automation rules. Text transforms only touch text-like clips; image /
        // file / etc. clips still flow through so metadata actions (move to group, pin,
        // mark sensitive, skip capture) can run on them too. (issue #71)
        let originalContent = newItem.content
        let result = AutomationEngine.shared.process(
            content: newItem.content,
            contentType: newItem.contentType,
            sourceApp: appInfo.bundleID,
            isSensitive: newItem.isSensitive,
            hasRichText: newItem.hasRichText,
            context: context
        )
        var captureOutputs: [CaptureOutput] = []
        var ruleSounds: [String] = []
        switch result {
        case .unchanged:
            break
        case .applied(let processed, _, let actions, let writeBack, let outputs):
            if actions.contains(.skipCapture) { return }
            applyAutomationActions(actions, processed: processed, to: newItem, writeBack: writeBack, context: context)
            if writeBack, newItem.contentType.isMergeable {
                mirrorTransformedTextToPasteboard(processed, original: originalContent)
            }
            captureOutputs = outputs
            ruleSounds = Self.soundNames(in: actions)
        case .pendingConfirmation(let processed, let ruleName, _, let actions, let writeBack, let outputs):
            let accepted = showAutomationConfirmation(
                ruleName: ruleName, original: newItem.content, processed: processed
            )
            if accepted {
                if actions.contains(.skipCapture) { return }
                applyAutomationActions(actions, processed: processed, to: newItem, writeBack: writeBack, context: context)
                if writeBack, newItem.contentType.isMergeable {
                    mirrorTransformedTextToPasteboard(processed, original: originalContent)
                }
                captureOutputs = outputs
                ruleSounds = Self.soundNames(in: actions)
            }
        }

        // An app that writes the same thing twice in a row isn't a second copy:
        // no second file / POST / sound for it.
        if reuseLatestDuplicate(of: newItem, isSMSCodeWrite: isSMSCodeWrite, in: context) { return }

        ruleSounds.last.map(SoundManager.play(storageKey:))
        if !captureOutputs.isEmpty {
            RuleOutputDelivery.deliverOnCapture(captureOutputs, item: newItem)
        }

        if let existingItem = findExistingDuplicate(for: newItem, in: context) {
            reuseExistingDuplicate(existingItem, with: newItem, in: context)
            cleanExpiredItems(in: context)
            ClipItemStore.saveAndNotify(context)
            SoundManager.playCopy()
            refreshLinkMetadataIfNeeded(for: existingItem, in: context)
            enqueueOCRIfNeeded(for: existingItem)
            enqueueVideoThumbnailIfNeeded(for: existingItem, in: context)
            return
        }

        context.insert(newItem)
        didInsert = true
        cleanExpiredItems(in: context)
        ClipItemStore.saveAndNotify(context)
        if let original = newItem.originalImageFilePath {
            OriginalImageOptimizer.shared.enqueueCaptured(itemID: newItem.itemID, path: original)
        }

        SoundManager.playCopy()

        refreshLinkMetadataIfNeeded(for: newItem, in: context)
        enqueueOCRIfNeeded(for: newItem)
        enqueueVideoThumbnailIfNeeded(for: newItem, in: context)
    }

    func captureCurrentClipboard(sourceApp: String? = nil, from pasteboard: NSPasteboard = .general) -> ClipItem? {
        // Parallel capture of every independent representation on the pasteboard.
        // `richText` is attached to text (not counted as an independent representation for .mixed judgement).
        let fileURLs = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        // Cover the four standard image UTIs so iPhone photos (HEIC), Safari drags
        // (often JPEG), and classic screenshots (PNG/TIFF) all get recognised as
        // images rather than falling through to the file / unknown path.
        let rawImageData = capturePasteboardImage(from: pasteboard)
        let rawText = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let richText = captureRichTextData(from: pasteboard)

        let hasFiles = !fileURLs.isEmpty
        let rawHasImage = rawImageData != nil
        let hasRawText = rawText != nil && !(rawText!.isEmpty)

        // Keep alternate formats and custom payloads (e.g. Telegram emoji IDs).
        // Taken only on the text paths that store it. Every image copy also lists AppKit's
        // legacy aliases ("Apple PNG pasteboard type", "NeXT TIFF v4.0 pasteboard type"),
        // which count as custom types here; snapshotting then reads every type, and reading
        // public.tiff makes AppKit decode the PNG and re-encode it as uncompressed TIFF —
        // 100–250MB of transient memory per full-screen screenshot, for a snapshot the image
        // clip never kept.
        func takeSnapshot(_ content: String) -> Data? {
            richText.data != nil || pasteboardHasThirdPartyTypes(pasteboard)
                ? capturePasteboardSnapshot(from: pasteboard, content: content, richTextType: richText.type)
                : nil
        }

        let paths = fileURLs.map(\.path)
        // An image an app copied out of its own storage (Photos, WeChat) — keep the image, not
        // a path that is about to vanish or can't be read. See `isAppPrivateImageCopy`.
        let declaresImage = pasteboard.pasteboardItems?.first?.types
            .contains(where: Self.PASTEBOARD_IMAGE_TYPES.contains) ?? false
        if Self.isAppPrivateImageCopy(filePaths: paths, declaresImage: declaresImage),
           let original = Self.completeImageFileData(at: paths[0]) ?? rawImageData {
            return makeImageClip(original: original, sourceApp: sourceApp)
        }
        if let clip = Self.appPrivateImagesClip(fileCount: paths.count, from: pasteboard, sourceApp: sourceApp) {
            return clip
        }

        // File URLs only (copied files/folders from Finder)
        if hasFiles {
            let content = paths.joined(separator: "\n")
            let fileType = Self.detectFileType(paths)
            // For image files, generate a small thumbnail (of the first file) for UI
            // preview only — multi-image copies need it too, otherwise the image-grid
            // tile has nothing to render. Paste writes the original file URLs — target
            // apps read full resolution from disk, so storing the original bytes here
            // would just bloat the DB (RAW exports / TIFFs can be GBs) and the next
            // backup encode pass.
            var imageData: Data?
            if fileType == .image, let firstImage = fileURLs.first {
                imageData = Self.generateImageFileThumbnail(at: firstImage)
            }
            return ClipItem(content: content, contentType: fileType, imageData: imageData, sourceApp: sourceApp)
        }

        // Rich-text content (browser, Word, Excel, Notes, TextEdit, ...) — prefer the text
        // path so we retain RTFD/HTML/RTF. The raw PNG that some sources expose alongside
        // (e.g. Excel rendering the selection as an image) is redundant for preview — the
        // rich text already conveys the content — and the pasteboard snapshot preserves it
        // byte-for-byte for paste-back.
        if hasRawText, richText.data != nil {
            let content = rawText!
            var detected = detectContentType(content)
            // Rich text sources are prose, not code — skip code-language detection which would
            // otherwise misread `--` / `->` as SQL/code.
            if detected.type == .code {
                detected = DetectedContent(type: .text, language: nil)
            }
            return ClipItem(
                content: content, contentType: detected.type,
                sourceApp: sourceApp, codeLanguage: detected.language,
                richTextData: richText.data, richTextType: richText.type,
                pasteboardSnapshot: takeSnapshot(content)
            )
        }

        // Image only (screenshots, copy image from apps that don't expose a file URL).
        if rawHasImage, let original = rawImageData {
            return makeImageClip(original: original, sourceApp: sourceApp)
        }

        // Plain text (no rich formatting). Still attach the snapshot when the source wrote
        // custom UTIs alongside (Telegram custom emoji, Qt-based apps, etc.) so paste-back
        // to the origin restores the hidden payload.
        guard let content = rawText, !content.isEmpty else { return nil }
        let detected = detectContentType(content)
        // Pre-decode `data:image/...;base64,` URIs into `imageData` so the row,
        // preview pane, and properties panel can render from a normal image bytes
        // representation instead of re-decoding the multi-megabyte string on every
        // access. The original URI string stays in `content` so paste-back returns
        // exactly what the user copied.
        let dataURIImageData: Data? = (detected.type == .link && DataImageURI.isBase64DataImageURI(content))
            ? DataImageURI.decodedImageData(from: content)
            : nil
        return ClipItem(
            content: content, contentType: detected.type,
            imageData: dataURIImageData,
            sourceApp: sourceApp, codeLanguage: detected.language,
            pasteboardSnapshot: takeSnapshot(content)
        )
    }

    /// Persists the verbatim original to our own cache file (any size, no transcode) and keeps
    /// only a small JPEG thumbnail in `imageData`, so list/preview never fault the full
    /// original off disk on selection. Paste/OCR read the original back via `sourceImageFileURL`
    /// (→ `originalImageFilePath`). If the cache write OR thumbnailing fails, falls back to
    /// storing the original inline in `imageData` so the image is never lost — just unoptimised.
    private func makeImageClip(original: Data, sourceApp: String?) -> ClipItem {
        if let cachePath = Self.writeOriginalImageToCache(original) {
            if let thumb = Self.makeThumbnailData(from: original) {
                let item = ClipItem(content: "[Image]", contentType: .image, imageData: thumb,
                                    originalImageFilePath: cachePath, sourceApp: sourceApp)
                // buildTitle measured the thumbnail; correct "Image (W×H)" to the original's dims.
                if let dims = ImageCache.shared.imageDimensions(for: original) {
                    item.displayTitle = "Image (\(Int(dims.width))×\(Int(dims.height)))"
                }
                return item
            }
            // Thumbnail failed — don't leave an orphan cache file; fall through to inline.
            try? FileManager.default.removeItem(atPath: cachePath)
        }
        return ClipItem(content: "[Image]", contentType: .image, imageData: original, sourceApp: sourceApp)
    }

    /// Returns true if the pasteboard carries at least one UTI whose prefix isn't in the
    /// Apple-standard set (`public.*`, `com.apple.*`, `NS*`, `CorePasteboardFlavorType`).
    /// Those third-party types are where apps like Telegram, Sketch, Figma stash custom
    /// payloads (emoji IDs, shape metadata, etc.) that only the origin can decode.
    func pasteboardHasThirdPartyTypes(_ pasteboard: NSPasteboard) -> Bool {
        guard let types = pasteboard.types else { return false }
        return types.contains { type in
            let raw = type.rawValue
            if raw.hasPrefix("public.") { return false }
            if raw.hasPrefix("com.apple.") { return false }
            if raw.hasPrefix("NS") { return false }
            if raw.hasPrefix("CorePasteboardFlavorType") { return false }
            return true
        }
    }

    /// Upper bound on the total bytes we'll persist in a single pasteboard snapshot.
    /// Protects the database from pathological clipboards (huge embedded PDFs, etc.).
    private static let MAX_SNAPSHOT_BYTES = 50 * 1024 * 1024
    /// Hard ceiling on raw pasteboard image bytes we'll cache to disk (un-encoded
    /// PNG/JPEG/HEIC/TIFF). Only an OOM safety valve for truly pathological clipboards
    /// (multi-hundred-MB Photoshop selections / RAW). 200 MB comfortably covers any real
    /// screenshot — an 8K Retina uncompressed TIFF is ~130 MB. (Tools like PixPin copy as
    /// uncompressed TIFF, which is why the old 20 MB cap silently dropped ordinary full-screen
    /// screenshots.) Must stay ≤ `MAX_PASTE_FILE_BYTES`: `imageBytesForExport()` reads the
    /// cached original back through `loadOriginalImageData`, which rejects files above that
    /// cap — a larger value here would leave a band where capture succeeds but paste silently
    /// degrades to the thumbnail. UI never loads these bytes (it reads the small thumbnail).
    private static let MAX_IMAGE_BYTES = MAX_PASTE_FILE_BYTES
    /// Skip rich-text clips above this size. RTFD with embedded images can balloon to GBs.
    private static let MAX_RICHTEXT_BYTES = 50 * 1024 * 1024
    // MAX_PASTE_FILE_BYTES lives at file scope (see top of file) so the nonisolated
    // helper that re-reads originals can use it without crossing actors.
    // FILE_THUMBNAIL_MAX_PIXELS lives at file scope (see top of file) so the
    // nonisolated thumbnail helper can read it without crossing actors.

    /// Office-internal UTI prefixes that we never want on the pasteboard when PasteMemo
    /// writes back. Word paste hijacks into its private internal clipboard whenever any
    /// `com.microsoft.*` type is present and ignores NSPasteboard — so every paste
    /// replays whatever Word last copied itself instead of our content (issue #28).
    /// Maccy, the most popular OSS macOS clipboard manager, takes the same approach.
    /// Stripping here is harmless for non-Word targets (they ignore these types) and
    /// essential for Word: without the MS types, Word falls back to the standard
    /// `public.rtf` / `public.html` path. Bold / color / font size survive; only
    /// Word-internal object references are lost.
    private static let OFFICE_PRIVATE_TYPE_PREFIXES: [String] = [
        "com.microsoft."
    ]

    /// Returns true when the given UTI is an Office-private type that would trigger
    /// Word's internal-clipboard hijack.
    private static func isOfficePrivateType(_ rawType: String) -> Bool {
        OFFICE_PRIVATE_TYPE_PREFIXES.contains { rawType.hasPrefix($0) }
    }

    /// Loads the full-resolution bytes of an image file at paste time so targets
    /// that don't follow file URLs still get the original quality. Returns nil
    /// when the file is missing or larger than `MAX_PASTE_FILE_BYTES` — callers
    /// then fall back to file URL only (file-savvy apps still work).
    nonisolated static func loadOriginalImageData(at path: String) -> Data? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = (attrs[.size] as? NSNumber)?.intValue,
              size <= MAX_PASTE_FILE_BYTES else {
            return nil
        }
        return try? Data(contentsOf: url)
    }

    /// Some apps copy an image as a file URL into their *own* storage plus the image bytes:
    /// Photos points into its library package (`….photoslibrary/…`, TCC-protected — macOS won't
    /// even prompt an app lacking the photos-library entitlement), WeChat into its purged
    /// `xwechat_files/…/temp/RWTemp/…`. The file branch stores only the path, so such clips
    /// ended up previewing and pasting nothing. True tells the caller to keep the image itself
    /// as a plain image clip.
    ///
    /// Files in user-managed places (Pictures, Downloads, iCloud Drive…) keep the path: they
    /// last, and storing a copy would duplicate every screenshot already saved on disk.
    /// `declaresImage` must mean the image type is declared on the pasteboard item, not merely
    /// convertible: a Finder file copy declares only the file's icon (`com.apple.icns`), which
    /// NSPasteboard turns into TIFF on request. Single file only — the raw image read covers
    /// just the first pasteboard item; several images go through `appPrivateImagesClip`.
    static func isAppPrivateImageCopy(
        filePaths: [String], declaresImage: Bool, homeDirectory: String = NSHomeDirectory()
    ) -> Bool {
        guard declaresImage, filePaths.count == 1 else { return false }
        return isAppPrivateImagePath(filePaths[0], homeDirectory: homeDirectory)
    }

    /// An image file inside an app's own storage (see `isAppPrivateImageCopy`). Image files
    /// only, so a video's poster frame never stands in for the video; GIF excluded because
    /// the kept copy pastes back as a still frame.
    static func isAppPrivateImagePath(_ path: String, homeDirectory: String = NSHomeDirectory()) -> Bool {
        let url = URL(fileURLWithPath: path)
        let ext = url.pathExtension.lowercased()
        guard ext != "gif", IMAGE_EXTENSIONS.contains(ext) else { return false }
        // `dropLast()`: copying the library package itself in Finder is an ordinary file copy.
        if url.pathComponents.dropLast().contains(where: { $0.lowercased().hasSuffix(".photoslibrary") }) {
            return true
        }
        let library = homeDirectory + "/Library/"
        let privatePrefixes = [
            library + "Containers/", library + "Group Containers/",
            library + "Caches/", library + "Application Support/",
            "/private/var/folders/", "/var/folders/", "/private/tmp/", "/tmp/",
        ]
        return privatePrefixes.contains(where: url.path.hasPrefix)
    }

    /// Several images copied out of an app's own storage at once (multi-select in Photos) —
    /// the multi-image counterpart of `isAppPrivateImageCopy`. Each pasteboard item carries
    /// its own file URL and image bytes; the bytes go into a folder the clip owns and the clip
    /// lists those files, like images copied in Finder. Keeping the source paths instead
    /// pasted bare names: the Photos library is unreadable to us and to most targets.
    /// Nil — the caller keeps the paths — unless every file is such an image and every item
    /// declares its bytes (a Finder copy declares only the icon, see `isAppPrivateImageCopy`).
    static func appPrivateImagesClip(
        fileCount: Int, from pasteboard: NSPasteboard, sourceApp: String?,
        directory: URL? = nil, homeDirectory: String = NSHomeDirectory()
    ) -> ClipItem? {
        guard (2...MAX_APP_PRIVATE_IMAGES).contains(fileCount),
              let items = pasteboard.pasteboardItems else { return nil }
        // Every item is checked before any bytes are read: a copy that keeps its paths costs nothing.
        var sources: [(path: String, item: NSPasteboardItem, type: NSPasteboard.PasteboardType)] = []
        for item in items {
            guard let string = item.string(forType: .fileURL),
                  let url = URL(string: string), url.isFileURL else { continue }
            guard isAppPrivateImagePath(url.path, homeDirectory: homeDirectory),
                  let type = PASTEBOARD_IMAGE_TYPES.first(where: item.types.contains) else { return nil }
            sources.append((url.path, item, type))
        }
        guard sources.count == fileCount,
              let directory = directory ?? ClipMerge.mergedFilesDirectory(),
              let copies = writeOwnedImageCopies(sourcePaths: sources.map(\.path), into: directory, data: { index in
                  let source = sources[index]
                  guard let data = completeImageFileData(at: source.path) ?? source.item.data(forType: source.type),
                        data.count <= MAX_IMAGE_BYTES else { return nil }
                  return data
              }) else { return nil }
        let thumbnail = generateImageFileThumbnail(at: URL(fileURLWithPath: copies[0]))
        return ClipItem(content: copies.joined(separator: "\n"), contentType: .image,
                        imageData: thumbnail, sourceApp: sourceApp)
    }

    /// Past this many the copy keeps its paths: the bytes are read on the main thread and
    /// Photos renders each one on request, so select-all-and-copy would freeze the app.
    static let MAX_APP_PRIVATE_IMAGES = 20

    /// Writes the images into a folder under `directory` named after their source paths, so
    /// copying the same pictures again lands on the same files and the clip dedups against the
    /// one already holding them — a fresh folder per copy would add a clip on every re-copy.
    /// Files keep the source's name with the extension of the bytes stored: Photos may hand
    /// over JPEG bytes for a `.heic` path. One image in memory at a time (`data(index)` reads
    /// it). Returns the paths in order, nil when any image can't be read or written.
    nonisolated static func writeOwnedImageCopies(
        sourcePaths: [String], into directory: URL, data: (Int) -> Data?
    ) -> [String]? {
        let key = SHA256.hash(data: Data(sourcePaths.joined(separator: "\n").utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
        let folder = directory.appendingPathComponent(key, isDirectory: true)
        let fileManager = FileManager.default
        let existed = fileManager.fileExists(atPath: folder.path)
        var usedNames: Set<String> = []
        var paths: [String] = []
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            for (index, sourcePath) in sourcePaths.enumerated() {
                try autoreleasepool {
                    guard let bytes = data(index) else { throw CocoaError(.fileReadUnknown) }
                    let base = URL(fileURLWithPath: sourcePath).deletingPathExtension().lastPathComponent
                    let ext = sniffImageExtension(from: bytes)
                    var name = "\(base).\(ext)"
                    var number = 1
                    while !usedNames.insert(name.lowercased()).inserted {
                        number += 1
                        name = "\(base) \(number).\(ext)"
                    }
                    let destination = folder.appendingPathComponent(name)
                    try bytes.write(to: destination, options: .atomic)
                    paths.append(destination.path)
                }
            }
        } catch {
            // A folder that was already there belongs to an earlier copy of these pictures.
            if !existed { try? fileManager.removeItem(at: folder) }
            return nil
        }
        return paths
    }

    /// The source file's bytes when they form a complete image, else nil and the caller keeps
    /// the pasteboard's bytes. The file comes first because the pasteboard's TIFF is often
    /// several times its size (WeChat: 625 KB TIFF for a small PNG). It's nil when the file is
    /// unreadable (Photos library) or still being written: WeChat creates its temp copy right
    /// around the moment we read it.
    nonisolated static func completeImageFileData(at path: String) -> Data? {
        guard let data = loadOriginalImageData(at: path), isCompleteImage(data) else { return nil }
        return data
    }

    /// ImageIO reads the header — dimensions included — of a half-written file without
    /// complaint, so JPEG and PNG must also end in their end marker (EOI / IEND chunk).
    nonisolated static func isCompleteImage(_ data: Data) -> Bool {
        if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            return data.suffix(2).elementsEqual([0xFF, 0xD9])
        }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            // Last chunk: length (4) + "IEND" (4) + CRC (4).
            return data.dropLast(4).suffix(4).elementsEqual(Array("IEND".utf8))
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    /// Generates a JPEG thumbnail (long edge `FILE_THUMBNAIL_MAX_PIXELS`) for an
    /// image file copied from Finder. Uses ImageIO so the source file is streamed,
    /// not fully decoded into memory — works fine for multi-GB RAW/TIFF originals.
    /// Returns nil if the file can't be read as an image.
    nonisolated static func generateImageFileThumbnail(at fileURL: URL) -> Data? {
        if let source = CGImageSourceCreateWithURL(fileURL as CFURL, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) {
            let options: [CFString: Any] = [
                kCGImageSourceShouldCache: false,
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: FILE_THUMBNAIL_MAX_PIXELS
            ]
            if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                let bitmap = NSBitmapImageRep(cgImage: cgImage)
                return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
            }
        }
        // Vector formats (SVG) — CGImageSource can't decode them. Fall back to
        // NSImage which handles SVG natively on macOS 14+, then rasterize to JPEG
        // at FILE_THUMBNAIL_MAX_PIXELS so downstream preview code is unchanged.
        return rasterizeVectorThumbnail(at: fileURL)
    }

    /// Grabs a frame from a video file as a small JPEG — the `.video` counterpart to
    /// `generateImageFileThumbnail`.
    ///
    /// Async on purpose: `AVAssetImageGenerator` decodes a frame, which is far too slow
    /// for the synchronous capture path images use. Infinite tolerance lets it settle on
    /// the nearest keyframe, so clips shorter than the requested 1s still yield an image
    /// instead of failing outright.
    nonisolated static func generateVideoFileThumbnail(at fileURL: URL) async -> Data? {
        let asset = AVURLAsset(url: fileURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: FILE_THUMBNAIL_MAX_PIXELS, height: FILE_THUMBNAIL_MAX_PIXELS)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        guard let result = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)) else {
            return nil
        }
        let bitmap = NSBitmapImageRep(cgImage: result.image)
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    /// Downsamples in-memory image bytes (a raw pasteboard TIFF/PNG) into a small JPEG
    /// thumbnail stored in `ClipItem.imageData` for UI display. ImageIO streams the source
    /// rather than fully decoding it, so even a 100 MB uncompressed TIFF is cheap. The full
    /// original is kept separately on disk (`originalImageFilePath`). Returns nil on
    /// undecodable input — the caller then keeps the original inline as a fallback.
    nonisolated static func makeThumbnailData(from data: Data, maxPixels: Int = FILE_THUMBNAIL_MAX_PIXELS) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [
            kCGImageSourceShouldCache: false
        ] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    /// `App Support/<bundleID>/Originals/` — holds verbatim-original cache files for raw
    /// clipboard images. Created on demand. nil if it can't be created.
    nonisolated static func originalsCacheDirectory() -> URL? {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.lifedever.pastememo"
        let dir = URL.applicationSupportDirectory
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("Originals", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            return nil
        }
    }

    /// Writes verbatim original image bytes to a uniquely-named cache file (extension picked
    /// from the magic bytes so the format reads back correctly) and returns its path.
    /// Returns nil on any failure — the caller then keeps the original inline in `imageData`
    /// so the image is never lost, just unoptimised.
    nonisolated static func writeOriginalImageToCache(_ data: Data) -> String? {
        guard let dir = originalsCacheDirectory() else { return nil }
        let url = dir.appendingPathComponent("\(UUID().uuidString).\(imageFileExtension(for: data))")
        do {
            try data.write(to: url, options: .atomic)
            return url.path
        } catch {
            return nil
        }
    }

    /// File extension inferred from image magic bytes, so the cached original's format reads
    /// back correctly (properties panel / badge derive the label from this). Defaults to "img".
    private nonisolated static func imageFileExtension(for data: Data) -> String {
        let b = [UInt8](data.prefix(12))
        guard b.count >= 4 else { return "img" }
        if b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return "png" }
        if b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return "jpg" }
        if b[0] == 0x47, b[1] == 0x49, b[2] == 0x46 { return "gif" }
        if (b[0] == 0x49 && b[1] == 0x49 && b[2] == 0x2A) ||
           (b[0] == 0x4D && b[1] == 0x4D && b[2] == 0x00 && b[3] == 0x2A) { return "tiff" }
        if b[0] == 0x42, b[1] == 0x4D { return "bmp" }
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46,
           b[8] == 0x57, b[9] == 0x45, b[10] == 0x42, b[11] == 0x50 { return "webp" }
        if b.count >= 8, b[4] == 0x66, b[5] == 0x74, b[6] == 0x79, b[7] == 0x70 { return "heic" }
        return "img"
    }

    /// Removes an original-bytes cache file backing a capture that ended up discarded
    /// (duplicate / skip-capture), so repeated duplicate copies don't leak files until the
    /// next launch sweep. No-op for nil / non-cache clips.
    nonisolated static func deleteOriginalCacheFile(at path: String?) {
        guard let path, !path.isEmpty else { return }
        try? FileManager.default.removeItem(atPath: path)
    }

    /// Launch-time GC for the Originals cache: deletes any cache file no live `ClipItem`
    /// references (permanently-deleted clips, expired clips, crash-orphaned captures).
    /// Both the on-disk file list and the referenced-path set are snapshotted synchronously
    /// *before* monitoring starts, so a screenshot copied moments later (whose file isn't in
    /// the snapshot) can never be swept by accident.
    @MainActor
    static func sweepOrphanedOriginalImageCacheFiles(in context: ModelContext) {
        guard let dir = originalsCacheDirectory() else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        guard !files.isEmpty else { return }
        // 查询失败就分不清哪些原图还被引用——宁可一个不删，也不能全删。
        guard let referenced = referencedOriginalImagePaths(in: context) else { return }
        Task.detached(priority: .utility) {
            for file in files where !referenced.contains(file.path) {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Every `originalImageFilePath` in the store plus the context's unsaved inserts and
    /// edits; nil when the store can't be read.
    ///
    /// Read with SQL rather than a fetch: the rows that reference a cache file are exactly the
    /// screenshot clips, and fetching them loads each one's thumbnail too — 1.5k clips ≈ 100MB
    /// and 1.2s on the main thread at launch, measured on 1.17.1-beta.1. `propertiesToFetch`
    /// doesn't help: SwiftData still loads the whole row.
    @MainActor
    static func referencedOriginalImagePaths(in context: ModelContext) -> Set<String>? {
        guard let db = SQLiteConnection.forStore(of: context) else { return nil }
        defer { db.close() }
        guard let saved = db.queryStringsIfSucceeded(
            "SELECT ZORIGINALIMAGEFILEPATH FROM ZCLIPITEM WHERE ZORIGINALIMAGEFILEPATH IS NOT NULL"
        ) else { return nil }
        // A fetch counted unsaved changes too; SQL only sees what's been saved.
        let pending = (context.insertedModelsArray + context.changedModelsArray)
            .compactMap { ($0 as? ClipItem)?.originalImageFilePath }
        return Set(saved).union(pending)
    }

    private nonisolated static func rasterizeVectorThumbnail(at fileURL: URL) -> Data? {
        guard let image = NSImage(contentsOf: fileURL) else { return nil }
        let original = image.size
        guard original.width > 0, original.height > 0 else { return nil }
        let maxPixel = CGFloat(FILE_THUMBNAIL_MAX_PIXELS)
        let scale = min(maxPixel / original.width, maxPixel / original.height, 1)
        let pixelWidth = Int((original.width * scale).rounded())
        let pixelHeight = Int((original.height * scale).rounded())
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelWidth,
            pixelsHigh: pixelHeight,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 32
        ) else { return nil }
        bitmap.size = NSSize(width: pixelWidth, height: pixelHeight)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.current = ctx
        image.draw(
            in: NSRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight),
            from: .zero,
            operation: .copy,
            fraction: 1.0
        )
        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
    }

    /// Pulls the first available raw image representation off the pasteboard, but
    /// drops it when the bytes exceed `MAX_IMAGE_BYTES`. Without the cap a single
    /// pathological clip (Photoshop selection, RAW export) can blow up both the
    /// SwiftData store and downstream backup encoding.
    private static let PASTEBOARD_IMAGE_TYPES: [NSPasteboard.PasteboardType] = [
        .png,
        NSPasteboard.PasteboardType("public.jpeg"),
        NSPasteboard.PasteboardType("public.heic"),
        .tiff
    ]

    private func capturePasteboardImage(from pasteboard: NSPasteboard) -> Data? {
        for type in Self.PASTEBOARD_IMAGE_TYPES {
            guard let data = pasteboard.data(forType: type) else { continue }
            if data.count > Self.MAX_IMAGE_BYTES { return nil }
            return data
        }
        return nil
    }

    // Order is the capture priority. The same mapping restores the selected format.
    private static let richFormats: [(name: String, type: NSPasteboard.PasteboardType)] = [
        ("rtfd", .rtfd), ("html", .html), ("rtf", .rtf)
    ]

    // NSPasteboard.types includes legacy names for the same data. AppKit recreates
    // these aliases when we write the UTI. Keep unknown third-party formats intact.
    private static let legacyAliases: [NSPasteboard.PasteboardType: NSPasteboard.PasteboardType] = {
        var aliases: [NSPasteboard.PasteboardType: NSPasteboard.PasteboardType] = [:]
        let tag = UTTagClass(rawValue: "com.apple.nspboard-type")
        for type in [NSPasteboard.PasteboardType.string, .html, .rtf, .rtfd, .png, .tiff, .pdf, .init("com.apple.webarchive")] {
            for name in UTType(type.rawValue)?.tags[tag] ?? [] {
                aliases[.init(name)] = type
            }
        }
        return aliases
    }()

    private func capturePasteboardSnapshot(from pasteboard: NSPasteboard, content: String, richTextType: String?) -> Data? {
        guard let types = pasteboard.types, !types.isEmpty else { return nil }
        // Detect Word cross-reference/bookmark copy BEFORE the blanket com.microsoft.*
        // strip below removes the link markers. When Word places a bookmark link on
        // the pasteboard, the .pdf representation is a bookmark-link image rather
        // than real paragraph content; targets that pick PDF first (Pages, Preview)
        // would paste the link image instead of text. Drop the .pdf in that case
        // so targets fall through to public.rtf / public.html.
        let msLinkSource = NSPasteboard.PasteboardType("com.microsoft.LinkSource")
        let msObjectLink = NSPasteboard.PasteboardType("com.microsoft.ObjectLink")
        let isWordBookmarkCopy = types.contains(msLinkSource) && types.contains(msObjectLink)
        let storedType = Self.richFormats.first { $0.name == richTextType }?.type
        // PNG alone makes AppKit offer an on-demand TIFF. Preserve an explicitly
        // supplied TIFF, but don't materialize the conversion just to store it.
        let generatedTIFF = types.contains(.png) && pasteboard.pasteboardItems?.contains {
            $0.types.contains(.tiff)
        } == false
        var dict: [String: Data] = [:]
        var totalBytes = 0
        for type in types {
            if type == storedType { continue }
            if let canonical = Self.legacyAliases[type], types.contains(canonical) { continue }
            if type == .tiff && generatedTIFF { continue }
            // Skip `dyn.*` aliases — macOS auto-generates them for legacy pasteboard
            // type names (e.g. `TelegramTextPboardType` also surfaces as `dyn.ah62d4rv4gu8...`).
            // Both point to identical bytes, so keeping them doubles the stored size
            // with no benefit.
            if type.rawValue.hasPrefix("dyn.") { continue }
            // Never persist the self-write marker in the snapshot. If it ever leaked
            // into the database, restoring that snapshot would re-apply the marker on
            // every paste and every subsequent poll would see it as "our write" — a
            // useless round-trip, and a stale artefact if the marker UTI ever changes.
            if type == .fromPasteMemo { continue }
            // Drop Office-private types unconditionally (issue #28) — Word's internal
            // clipboard hijack reads these and ignores NSPasteboard. This also removes
            // the LinkSource + ObjectLink pair.
            if Self.isOfficePrivateType(type.rawValue) { continue }
            // In a Word bookmark copy, also drop the bogus bookmark-link PDF.
            if isWordBookmarkCopy, type == .pdf { continue }
            guard let data = pasteboard.data(forType: type) else { continue }
            // content is trimmed. Keep the source string if it contains extra whitespace.
            if type == .string && data.elementsEqual(content.utf8) { continue }
            totalBytes += data.count
            if totalBytes > Self.MAX_SNAPSHOT_BYTES { return nil }
            dict[type.rawValue] = data
        }
        guard !dict.isEmpty else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    }

    private static func snapshotFormats(_ data: Data) -> [String: Data]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Data]
    }

    /// Archive-only rules and long relay entries can change the displayed text
    /// while keeping the source formatting. In that case the original is an extra.
    static func snapshotPreservingText(of clip: ClipItem) -> Data? {
        let snapshot = clip.pasteboardSnapshot
        guard snapshot != nil || clip.hasRichText else { return nil }
        let key = NSPasteboard.PasteboardType.string.rawValue
        var formats: [String: Data] = [:]
        if let snapshot {
            guard let original = snapshotFormats(snapshot), original[key] == nil else { return snapshot }
            formats = original
        }
        let bytes = formats.values.reduce(clip.content.utf8.count) { $0 + $1.count }
        guard bytes <= MAX_SNAPSHOT_BYTES else { return snapshot }
        formats[key] = Data(clip.content.utf8)
        return try? PropertyListSerialization.data(fromPropertyList: formats, format: .binary, options: 0)
    }

    /// Old full snapshots and supplements use the same plist. Original bytes win,
    /// including an untrimmed string and any alternate rich formats.
    @discardableResult
    func restorePasteboardSnapshot(_ data: Data?, to pasteboard: NSPasteboard,
                                   content: String? = nil, richTextData: Data? = nil, richTextType: String? = nil) -> Bool {
        var formats: [String: Data] = [:]
        if let data {
            guard let dict = Self.snapshotFormats(data) else { return false }
            formats = dict.filter { !Self.isOfficePrivateType($0.key) }
        }
        if let richTextData, let type = Self.richFormats.first(where: { $0.name == richTextType })?.type,
           formats[type.rawValue] == nil {
            formats[type.rawValue] = richTextData
        }
        guard !formats.isEmpty else { return false }
        pasteboard.clearContents()
        if let content, formats[NSPasteboard.PasteboardType.string.rawValue] == nil {
            pasteboard.setString(content, forType: .string)
        }
        for (type, bytes) in formats {
            pasteboard.setData(bytes, forType: .init(type))
        }
        return true
    }

    private func captureRichTextData(from pasteboard: NSPasteboard) -> (data: Data?, type: String?) {
        for format in Self.richFormats {
            if let data = pasteboard.data(forType: format.type), data.count <= Self.MAX_RICHTEXT_BYTES {
                return (data, format.name)
            }
        }
        return (nil, nil)
    }

    /// Writes a previously-captured rich-text blob back to the pasteboard under its original type,
    /// and — when it's an RTFD container — also fills in HTML / RTF fallbacks so apps
    /// that can't read RTFD (e.g. Word, most browsers) still receive an equivalent representation.
    private func writeRichTextData(_ data: Data, type: String?, to pasteboard: NSPasteboard) {
        switch type {
        case "rtfd":
            pasteboard.setData(data, forType: .rtfd)
            // Derive HTML (with inline base64 images) and RTF fallbacks. Apps that can't read
            // RTFD will pick HTML — Word, Mail, browsers, etc.
            if let attr = try? NSAttributedString(
                data: data,
                options: [.documentType: NSAttributedString.DocumentType.rtfd],
                documentAttributes: nil
            ) {
                let range = NSRange(location: 0, length: attr.length)
                // AppKit's HTML exporter drops fileWrapper-based image attachments, so build
                // our own HTML string with base64-inlined <img> tags.
                if pasteboard.data(forType: .html) == nil,
                   let html = Self.htmlWithInlineImages(from: attr) {
                    pasteboard.setData(html, forType: .html)
                }
                if pasteboard.data(forType: .rtf) == nil,
                   let rtf = try? attr.data(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
                    pasteboard.setData(rtf, forType: .rtf)
                }
            }
        case "html":
            pasteboard.setData(data, forType: .html)
        default:
            pasteboard.setData(data, forType: .rtf)
        }
    }

    /// Builds a minimal HTML document from an NSAttributedString where image attachments
    /// are encoded inline as base64 `data:` URIs. AppKit's native HTML export drops such
    /// attachments, so we produce them manually. Formatting is intentionally simple — the
    /// goal is to keep *images* intact for apps like Word that read HTML but not RTFD.
    private static func htmlWithInlineImages(from attr: NSAttributedString) -> Data? {
        var html = "<html><body>"
        let fullRange = NSRange(location: 0, length: attr.length)
        attr.enumerateAttribute(.attachment, in: fullRange, options: []) { value, range, _ in
            if let attachment = value as? NSTextAttachment,
               let image = attachment.image
                ?? (attachment.fileWrapper?.regularFileContents).flatMap(NSImage.init(data:)),
               let tiff = image.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiff),
               let png = bitmap.representation(using: .png, properties: [:]) {
                let base64 = png.base64EncodedString()
                html += "<img src=\"data:image/png;base64,\(base64)\" />"
            } else {
                let substring = attr.attributedSubstring(from: range).string
                html += escapeHTML(substring)
            }
        }
        html += "</body></html>"
        return html.data(using: .utf8)
    }

    private static func escapeHTML(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: "<br/>")
    }

    private static let VIDEO_EXTENSIONS: Set<String> = [
        "mp4", "mov", "avi", "mkv", "wmv", "flv", "webm", "m4v", "mpg", "mpeg", "3gp"
    ]

    static let IMAGE_EXTENSIONS: Set<String> = [
        "png", "jpg", "jpeg", "gif", "bmp", "tiff", "tif", "webp", "heic", "heif", "svg", "ico"
    ]

    private static let AUDIO_EXTENSIONS: Set<String> = [
        "mp3", "wav", "aac", "flac", "m4a", "ogg", "wma", "aiff", "alac", "opus"
    ]

    private static let DOCUMENT_EXTENSIONS: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "pages", "numbers", "keynote", "rtf", "rtfd",
        "csv", "tsv", "txt", "md", "markdown",
        "odt", "ods", "odp", "epub"
    ]

    private static let ARCHIVE_EXTENSIONS: Set<String> = [
        "zip", "rar", "7z", "tar", "gz", "bz2", "xz",
        "tgz", "tbz2", "zst", "lz", "lzma", "cab", "iso", "dmg"
    ]

    private static let APPLICATION_EXTENSIONS: Set<String> = [
        "app", "pkg", "mpkg", "exe", "msi", "deb", "rpm", "apk", "ipa"
    ]

    static func detectFileType(_ paths: [String]) -> ClipContentType {
        let extensions = paths.compactMap { URL(fileURLWithPath: $0).pathExtension.lowercased() }
        let isDir = paths.count == 1 && {
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: paths[0], isDirectory: &isDirectory)
            return isDirectory.boolValue
        }()
        // .app bundles are directories
        if isDir, extensions.first == "app" { return .application }
        if extensions.allSatisfy({ Self.VIDEO_EXTENSIONS.contains($0) }) { return .video }
        if extensions.allSatisfy({ Self.AUDIO_EXTENSIONS.contains($0) }) { return .audio }
        if extensions.allSatisfy({ Self.IMAGE_EXTENSIONS.contains($0) }) { return .image }
        if extensions.allSatisfy({ Self.DOCUMENT_EXTENSIONS.contains($0) }) { return .document }
        if extensions.allSatisfy({ Self.ARCHIVE_EXTENSIONS.contains($0) }) { return .archive }
        if extensions.allSatisfy({ Self.APPLICATION_EXTENSIONS.contains($0) }) { return .application }
        return .file
    }

    func findExistingDuplicate(for newItem: ClipItem, in context: ModelContext) -> ClipItem? {
        if newItem.contentType == .image, newItem.content == "[Image]" {
            return findDuplicatePasteboardImage(for: newItem, in: context)
        }
        let content = newItem.content
        let descriptor = FetchDescriptor<ClipItem>(
            predicate: #Predicate<ClipItem> { item in
                item.content == content
            },
            sortBy: [
                SortDescriptor(\.lastUsedAt, order: .reverse),
                SortDescriptor(\.createdAt, order: .reverse),
            ]
        )

        guard let matches = try? context.fetch(descriptor) else { return nil }
        return matches.first(where: { self.matchesDuplicateCandidate($0, with: newItem) })
    }

    /// Every raw clipboard image has the same `content` ("[Image]"), so matching on content
    /// alone pulls in every image clip in the library, bytes included, on each copy — 1.5k
    /// images cost ~300MB of peak memory per screenshot on 1.17.0, and malloc kept most of it.
    /// Narrow by fingerprint instead. Clips without one yet (older than the field, imported,
    /// restored) are still compared by bytes and get theirs filled in, so that full pass
    /// happens once; after it a copy loads only the clips holding the same picture.
    private func findDuplicatePasteboardImage(for newItem: ClipItem, in context: ModelContext) -> ClipItem? {
        let content = newItem.content
        let fingerprint: String? = ClipItem.imageFingerprint(of: newItem.imageData)
        // Saved with the new clip when it isn't a duplicate.
        newItem.imageFingerprint = fingerprint
        let descriptor = FetchDescriptor<ClipItem>(
            predicate: #Predicate<ClipItem> { item in
                item.content == content
                    && (item.imageFingerprint == fingerprint || item.imageFingerprint == nil)
            },
            sortBy: [
                SortDescriptor(\.lastUsedAt, order: .reverse),
                SortDescriptor(\.createdAt, order: .reverse),
            ]
        )
        guard let candidates = try? context.fetch(descriptor) else { return nil }

        var match: ClipItem?
        var filledFingerprints = false
        for candidate in candidates {
            if candidate.imageFingerprint == nil {
                candidate.imageFingerprint = ClipItem.imageFingerprint(of: candidate.imageData)
                filledFingerprints = true
            }
            // Same fingerprint still compares the bytes: a match is only ever the same picture.
            if match == nil, matchesDuplicateCandidate(candidate, with: newItem) {
                match = candidate
            }
        }
        if filledFingerprints {
            // The fill pass just loaded every unfingerprinted image; hand the freed pages back
            // once this capture is done with them.
            DispatchQueue.main.async { ImageCache.shared.reclaimFreedMemory() }
        }
        return match
    }

    func reuseExistingDuplicate(_ existingItem: ClipItem, with newItem: ClipItem, in context: ModelContext) {
        let now = Date()
        existingItem.lastUsedAt = now
        existingItem.sourceApp = newItem.sourceApp
        existingItem.sourceAppBundleID = newItem.sourceAppBundleID
        existingItem.displayTitle = newItem.displayTitle
        if newItem.smsMessageText != nil {
            existingItem.smsMessageText = newItem.smsMessageText
        }

        if existingItem.imageData == nil {
            existingItem.imageData = newItem.imageData
        } else if existingItem.contentType == .image, existingItem.content != "[Image]",
                  let fresh = newItem.imageData, fresh != existingItem.imageData {
            // Same file copied again after it changed (CleanShot re-saves an annotated shot
            // under the same name): the clip pastes the file as it is now, so the thumbnail
            // should show that too.
            existingItem.imageData = fresh
            ImageCache.shared.invalidate(key: existingItem.itemID)
        }
        refreshFormatting(of: existingItem, from: newItem)
        if existingItem.codeLanguage == nil {
            existingItem.codeLanguage = newItem.codeLanguage
        }
        if newItem.isSensitive {
            existingItem.isSensitive = true
        }
        if newItem.isPinned {
            existingItem.isPinned = true
        }
        if existingItem.groupName == nil, let groupName = newItem.groupName, !groupName.isEmpty {
            existingItem.groupName = groupName
            upsertSmartGroup(name: groupName, context: context)
        }
    }

    // A new copy replaces all three fields together, including a plain-text copy.
    @discardableResult
    private func refreshFormatting(of item: ClipItem, from copy: ClipItem) -> Bool {
        guard copy.contentType.isMergeable,
              item.richTextType != copy.richTextType || item.richTextData != copy.richTextData ||
              item.pasteboardSnapshot != copy.pasteboardSnapshot else { return false }
        item.richTextData = copy.richTextData
        item.richTextType = copy.richTextType
        item.pasteboardSnapshot = copy.pasteboardSnapshot
        return true
    }

    /// Consecutive duplicates skip rule outputs and sounds but can change formatting.
    func reuseLatestDuplicate(of newItem: ClipItem, isSMSCodeWrite: Bool, in context: ModelContext) -> Bool {
        // fetchLimit 必须有：这里只看最新一条，没有 limit 会把全表（万条级）物化到
        // 内存，每次复制都在主线程卡数百毫秒（11k 条实测 ~220ms vs 4ms）。
        var descriptor = FetchDescriptor<ClipItem>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        descriptor.fetchLimit = 1
        guard let latest = try? context.fetch(descriptor).first,
              matchesDuplicateCandidate(latest, with: newItem) else { return false }
        var changed = refreshFormatting(of: latest, from: newItem)
        // AutoFill may have written the same code just before the SMS watcher.
        if isSMSCodeWrite, latest.smsMessageText == nil {
            Self.adoptSMSAttribution(latest, from: newItem)
            changed = true
        }
        if changed { ClipItemStore.saveAndNotify(context) }
        return true
    }

    // MARK: - SMS code attribution

    /// What `SMSCodeWatcher` last put on the pasteboard. When the user picks macOS's
    /// "From Messages" verification-code suggestion in another app, the system writes the
    /// same code to the pasteboard itself — without our marker, often a fraction of a
    /// second after our write and so before the 0.5 s poll has seen ours (2026-10-17: the
    /// code landed as a Google Chrome clip with no SMS text). Matching on the code keeps
    /// such a write attributed to Messages.
    private var recentSMSCode: SMSCodeWrite?

    struct SMSCodeWrite: Equatable {
        let code: String
        let message: String
        let at: Date
    }

    /// How long after the watcher's write the same code still counts as the SMS code.
    nonisolated static let SMS_ATTRIBUTION_WINDOW: TimeInterval = 60

    /// Called by `SMSCodeWatcher` right before it writes `code` to the pasteboard.
    func noteSMSCodeWrite(code: String, message: String) {
        recentSMSCode = SMSCodeWrite(code: code, message: message, at: Date())
    }

    /// The SMS text a capture should carry, or nil when it isn't an SMS code: our marker
    /// when present, else the watcher's recent write when the pasteboard holds that code.
    nonisolated static func smsBody(marker: String?, pasteboardText: String?,
                                    recent: SMSCodeWrite?, now: Date = Date()) -> String? {
        if let marker { return marker }
        guard let recent, now.timeIntervalSince(recent.at) < SMS_ATTRIBUTION_WINDOW,
              let text = pasteboardText?.trimmingCharacters(in: .whitespacesAndNewlines),
              text == recent.code else { return nil }
        return recent.message
    }

    /// Re-attribute an existing clip to Messages, the way a fresh SMS-code capture is.
    static func adoptSMSAttribution(_ item: ClipItem, from smsCapture: ClipItem) {
        item.sourceApp = smsCapture.sourceApp
        item.sourceAppBundleID = smsCapture.sourceAppBundleID
        item.smsMessageText = smsCapture.smsMessageText
        item.isSensitive = false
    }

    private func matchesDuplicateCandidate(_ existingItem: ClipItem, with newItem: ClipItem) -> Bool {
        guard existingItem.content == newItem.content else {
            return false
        }

        let existingIsRelaxedText = existingItem.contentType == .text
        let newIsRelaxedText = newItem.contentType == .text

        if existingItem.contentType == newItem.contentType {
            if existingItem.contentType == .image {
                // A file-backed image is its file: the same path is the same clip, whatever the
                // thumbnail says (an edited file thumbnails differently — CleanShot re-saves
                // under the same name). Pasteboard images (`[Image]`) compare the pictures.
                return existingItem.content != "[Image]" || existingItem.imageData == newItem.imageData
            }
            if existingItem.contentType == .mixed {
                // Mixed items carry multiple independent representations; any difference in
                // image bytes or file path list means it's a distinct clip.
                if existingItem.imageData != newItem.imageData { return false }
                if existingItem.filePaths != newItem.filePaths { return false }
                return true
            }
            if existingIsRelaxedText && newIsRelaxedText {
                // The words are the identity. Comparing formatting bytes too split every copy
                // from sources that stamp each one with a fresh ID (WPS / 金山文档 embeds a new
                // `ksDocClipboardId` GUID per copy); the latest formatting is kept on reuse.
                return true
            }
            // For non-text, non-image types (.link, .code, .phone, .color,
            // .file, .email, .video, .audio, .document, ...), the content
            // string is the authoritative identity — an identical URL copied
            // from Chrome vs Terminal should merge even if Chrome attached
            // HTML rich text and Terminal didn't.
            return true
        }

        guard existingIsRelaxedText, newIsRelaxedText else {
            return false
        }

        let existingHasRichText = existingItem.richTextData != nil
        let newHasRichText = newItem.richTextData != nil
        return existingHasRichText != newHasRichText
    }

    private func refreshLinkMetadataIfNeeded(for item: ClipItem, in context: ModelContext) {
        guard item.contentType == .link else { return }
        guard item.linkTitle == nil || item.faviconData == nil else { return }

        // Honour the user's privacy preferences: offline mode is the master
        // override (no network at all); otherwise disabling web preview or
        // preferring the raw URL also suppresses the background metadata
        // fetch — without this gate, PasteMemo silently GETs every copied
        // link (issue #46).
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: "offlineModeEnabled") { return }
        let webPreviewEnabled = (defaults.object(forKey: "webPreviewEnabled") as? Bool) ?? true
        let showLinkURL = (defaults.object(forKey: "showLinkURL") as? Bool) ?? false
        guard webPreviewEnabled, !showLinkURL else { return }

        let targetItem = item
        let urlString = item.content
        Task {
            let metadata = await LinkMetadataFetcher.shared.fetchMetadata(urlString: urlString)
            await MainActor.run {
                // 抓取期间条目可能被删、或被用户改成了别的链接：旧网址的标题不能写回去
                guard !targetItem.isGone, targetItem.content == urlString else { return }
                if let title = metadata.title { targetItem.linkTitle = title }
                if let favicon = metadata.faviconData { targetItem.faviconData = favicon }
                ClipItemStore.saveAndNotifyContent(context)
            }
        }
    }

    // MARK: - Edit

    /// Save what the user typed in the editor (⌘E in the quick panel, edit in the main
    /// window), undoable from the toast like every other history change.
    @discardableResult
    func saveEdit(_ newContent: String, to item: ClipItem, context: ModelContext) -> Bool {
        var saved = false
        ClipUndoCoordinator.shared.perform(context: context) { change in
            change.willModify(item)
            saved = applyEditedContent(newContent, to: item, context: context)
            return saved ? L10n.tr("edit.undo.toast") : nil
        }
        return saved
    }

    /// 用户在主窗口 / 快捷面板里改写了条目文字。内容没变（或改成空）时什么都不做、返回 false
    /// ——只是进编辑看一眼就粘贴，不该把富文本格式丢掉。
    ///
    /// 富文本和剪贴板快照一起清掉：粘贴时快照会被原样回放（`writeToPasteboard`），留着它
    /// 贴出来的还是改之前的内容。
    ///
    /// 类型：文本和代码之间不重判（用户可能在属性里手动切过，改一个字就被识别器翻回去不合理）；
    /// 链接 / 颜色 / 电话这类格式型的按新内容重判，改完不再是链接的不能还挂着旧网页标题。
    /// 识别成文件路径的仍按文本存：用户改的是一段文字，粘出去变成文件不对。
    @discardableResult
    func applyEditedContent(_ newContent: String, to item: ClipItem, context: ModelContext) -> Bool {
        guard !item.isGone, !newContent.isEmpty, newContent != item.content else { return false }

        let oldType = item.contentType
        let detected = detectContentType(newContent)
        var newType: ClipContentType = detected.type == .file ? .text : detected.type
        let textual: Set<ClipContentType> = [.text, .code]
        if textual.contains(oldType), textual.contains(newType) {
            newType = oldType
        } else {
            item.codeLanguage = newType == .code ? detected.language : nil
        }

        if oldType == .link || newType == .link {
            item.linkTitle = nil
            item.faviconData = nil
        }
        if newType == .link, DataImageURI.isBase64DataImageURI(newContent) {
            item.imageData = DataImageURI.decodedImageData(from: newContent)
        } else if oldType == .link {
            item.imageData = nil
        }

        item.content = newContent
        item.contentType = newType
        item.richTextData = nil
        item.richTextType = nil
        item.pasteboardSnapshot = nil
        item.displayTitle = ClipItem.buildTitle(content: newContent, contentType: newType, imageData: item.imageData)
        // 只升不降：手动标过敏感的，改个错字不该被识别器悄悄取消
        item.isSensitive = item.isSensitive || SensitiveDetector.isSensitive(
            content: newContent,
            sourceAppBundleID: item.sourceAppBundleID,
            contentType: newType
        )
        ClipItemStore.saveAndNotifyContent(context)
        refreshLinkMetadataIfNeeded(for: item, in: context)
        return true
    }

    private func enqueueOCRIfNeeded(for item: ClipItem) {
        guard item.contentType == .image, item.imageData != nil else { return }
        OCRTaskCoordinator.shared.enqueue(itemID: item.itemID)
    }

    /// Videos get their thumbnail after the fact, since decoding a frame is far too slow
    /// for the synchronous capture path.
    ///
    /// Persisting it matters more here than for image files: video clips overwhelmingly
    /// come from self-cleaning temp dirs (CleanShot's media folder, WeChat's container,
    /// browser downloads), so with nothing stored the preview turns permanently gray the
    /// moment the source app tidies up — which it always eventually does.
    private func enqueueVideoThumbnailIfNeeded(for item: ClipItem, in context: ModelContext) {
        guard item.contentType == .video, item.imageData == nil else { return }
        guard let path = item.content.components(separatedBy: "\n").first(where: { !$0.isEmpty }) else { return }

        let targetItem = item
        Task(priority: .utility) {
            guard let data = await Self.generateVideoFileThumbnail(at: URL(fileURLWithPath: path)) else { return }
            await MainActor.run {
                // Frame decoding takes a while; the clip can be deleted or filled in by the
                // backfill pass before we get back.
                guard !targetItem.isDeleted, targetItem.imageData == nil else { return }
                targetItem.imageData = data
                ClipItemStore.saveAndNotifyContent(context)
            }
        }
    }

    /// One-shot pass over video clips stored before thumbnails were persisted. Clips whose
    /// source file is already gone are skipped — nothing can be recovered for those, and
    /// retrying them on every launch would just burn I/O.
    ///
    /// Runs sequentially: frame decoding is expensive, and this is strictly background
    /// catch-up work with no deadline.
    func backfillVideoThumbnails(in context: ModelContext) {
        let descriptor = FetchDescriptor<ClipItem>(
            predicate: #Predicate<ClipItem> { $0.contentTypeRaw == "video" && $0.imageData == nil }
        )
        guard let pending = try? context.fetch(descriptor), !pending.isEmpty else { return }

        Task(priority: .utility) {
            var wrote = false
            for item in pending {
                guard !item.isDeleted,
                      let path = item.content.components(separatedBy: "\n").first(where: { !$0.isEmpty }),
                      FileAvailability.check(path).isAvailable,
                      let data = await Self.generateVideoFileThumbnail(at: URL(fileURLWithPath: path)) else { continue }
                await MainActor.run {
                    guard !item.isDeleted, item.imageData == nil else { return }
                    item.imageData = data
                    wrote = true
                }
            }
            // One save for the whole pass — nothing to persist if every clip was skipped.
            if wrote {
                await MainActor.run { ClipItemStore.saveAndNotifyContent(context) }
            }
        }
    }

    private func cleanExpiredItems(in context: ModelContext) {
        purgeExpiredSensitiveItems(in: context)
        guard let cutoff = ProManager.shared.retentionCutoffDate else { return }

        let candidates = Self.fetchExpiredCandidates(in: context, cutoff: cutoff)
        guard !candidates.isEmpty else { return }

        let preservedGroupNames = SmartGroupRetention.preservedGroupNames(in: context)
        let expiredItems = SmartGroupRetention.filterDeletableItems(candidates, preservedGroupNames: preservedGroupNames)
        guard !expiredItems.isEmpty else { return }
        deleteExpired(expiredItems, in: context)
    }

    // MARK: - Sensitive retention

    private var sensitiveSweepTimer: Timer?

    /// Sweeps expired sensitive clips once a minute while a sensitive retention is
    /// set — a 10-minute limit can't wait for the next copy to be enforced. Cheap to
    /// call repeatedly; starts / stops the timer only when the setting flips.
    func updateSensitiveSweep() {
        let active = SensitiveRetention.minutes > 0
        if active, sensitiveSweepTimer == nil {
            sensitiveSweepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.sweepSensitiveNow() }
            }
            sweepSensitiveNow()
        } else if !active, let timer = sensitiveSweepTimer {
            timer.invalidate()
            sensitiveSweepTimer = nil
        }
    }

    func sweepSensitiveNow() {
        guard let container = modelContainer else { return }
        let context = container.mainContext
        if purgeExpiredSensitiveItems(in: context) > 0 {
            ClipItemStore.saveAndNotify(context)
        }
    }

    @discardableResult
    func purgeExpiredSensitiveItems(in context: ModelContext) -> Int {
        guard let cutoff = SensitiveRetention.cutoff() else { return 0 }
        let expired = SensitiveRetention.expiredItems(in: context, cutoff: cutoff)
        guard !expired.isEmpty else { return 0 }
        deleteExpired(expired, in: context)
        return expired.count
    }

    private func deleteExpired(_ expiredItems: [ClipItem], in context: ModelContext) {
        let hasGroupedItems = expiredItems.contains { $0.groupName != nil }
        // Expiry is permanent (never undoable) — reclaim each clip's original-bytes cache
        // file now rather than leaving it for the next launch sweep.
        for item in expiredItems { Self.deleteOriginalCacheFile(at: item.originalImageFilePath) }
        ClipItemStore.deleteAndNotify(expiredItems, from: context)
        if hasGroupedItems {
            recalculateAllGroupCounts(context: context)
        }
    }

    /// SQL-pushed pre-filter: only items already past retention cutoff and not pinned.
    /// Preserved-group filtering happens in memory afterwards (in-set lookup, cheap).
    /// Extracted to make the SwiftData `#Predicate` directly unit-testable.
    static func fetchExpiredCandidates(in context: ModelContext, cutoff: Date) -> [ClipItem] {
        let descriptor = FetchDescriptor<ClipItem>(
            predicate: #Predicate { $0.createdAt < cutoff && !$0.isPinned }
        )
        return (try? context.fetch(descriptor)) ?? []
    }

    // MARK: - Content Detection

    struct DetectedContent {
        let type: ClipContentType
        let language: String?
    }

    func detectContentType(_ content: String) -> DetectedContent {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)

        if isPhone(trimmed) { return DetectedContent(type: .phone, language: nil) }
        if isColor(trimmed) { return DetectedContent(type: .color, language: nil) }
        if isURL(trimmed) || trimmed.hasPrefix("data:image/") { return DetectedContent(type: .link, language: nil) }
        if isFilePath(trimmed) { return DetectedContent(type: .file, language: nil) }
        if let lang = CodeDetector.detectLanguage(trimmed) {
            return DetectedContent(type: .code, language: lang.rawValue)
        }

        return DetectedContent(type: .text, language: nil)
    }

    private func isPhone(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Chinese mobile: 1xx xxxx xxxx (with optional spaces/dashes)
        if trimmed.range(of: #"^1\d[\d\s\-]{9,13}$"#, options: .regularExpression) != nil {
            let digits = trimmed.filter(\.isNumber)
            if digits.count == 11 { return true }
        }
        // Chinese landline: (0xx) xxxx-xxxx or 0xx-xxxx-xxxx
        if trimmed.range(of: #"^[\(]?0\d{2,3}[\)]?[\s\-]?\d{7,8}$"#, options: .regularExpression) != nil {
            return true
        }
        // International: +xx xxx... (7-15 digits total)
        if trimmed.range(of: #"^\+\d[\d\s\-\(\)]{6,19}$"#, options: .regularExpression) != nil {
            let digits = trimmed.filter(\.isNumber)
            if (7...15).contains(digits.count) { return true }
        }
        return false
    }

    private func isColor(_ text: String) -> Bool {
        // #RGB, #RRGGBB, #RRGGBBAA
        if text.range(of: #"^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$"#, options: .regularExpression) != nil {
            return true
        }
        // rgb(r,g,b) / rgba(r,g,b,a)
        if text.range(of: #"^rgba?\(\s*\d{1,3}\s*,\s*\d{1,3}\s*,\s*\d{1,3}"#, options: .regularExpression) != nil {
            return true
        }
        // hsl(h,s%,l%) / hsla(h,s%,l%,a)
        if text.range(of: #"^hsla?\(\s*\d{1,3}\s*,"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    private func isURL(_ text: String) -> Bool {
        guard !text.contains("\n") else { return false }
        // Full URL: https://example.com
        if text.range(of: #"^https?://\S+$"#, options: .regularExpression) != nil,
           let url = URL(string: text), url.host != nil {
            return true
        }
        // Bare domain: example.com, sub.example.com/path
        if text.range(of: #"^[a-zA-Z0-9]([a-zA-Z0-9-]*\.)+[a-zA-Z]{2,}(/\S*)?$"#, options: .regularExpression) != nil {
            // Reject if the trailing label is a common file extension and
            // the text has no URL path (e.g. "mn-little-yellow-duck.conf"
            // or "foo.bar.json"). This avoids misclassifying config file
            // names as links. Shared with `TextEntityExtractor` — see
            // `URL.looksLikeFilename`.
            return !URL.looksLikeFilename(text)
        }
        return false
    }

    private func isFilePath(_ text: String) -> Bool {
        guard text.hasPrefix("/") || text.hasPrefix("~") else { return false }
        let lines = text.components(separatedBy: .newlines).filter { !$0.isEmpty }
        guard lines.allSatisfy({ $0.hasPrefix("/") || $0.hasPrefix("~") }) else { return false }
        // At least one path must actually exist on disk
        return lines.contains { line in
            let expanded = NSString(string: line).expandingTildeInPath
            return FileManager.default.fileExists(atPath: expanded)
        }
    }

    // MARK: - Paste

    func paste(_ item: ClipItem) {
        writeToPasteboard(item)
        lastChangeCount = NSPasteboard.general.changeCount
        skipRelayMonitorIfActive()
        SoundManager.playPaste()

        Task { @MainActor in
            try? await Task.sleep(for: PASTE_SIMULATION_DELAY)
            simulateCommandV()
        }
    }

    /// Extract filenames from a file-path content string (newline-separated paths).
    /// Returns nil if no valid filenames can be extracted.
    private func filenamesFromContent(_ content: String) -> String? {
        let names = content.components(separatedBy: "\n")
            .filter { !$0.isEmpty }
            .map { URL(fileURLWithPath: $0).lastPathComponent }
        return names.isEmpty ? nil : names.joined(separator: "\n")
    }

    func writeToPasteboard(_ item: ClipItem, targetApp: NSRunningApplication? = nil) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        fill(pasteboard, with: item, targetApp: targetApp)
        pasteboard.markAsPasteMemoWrite()
        lastChangeCount = NSPasteboard.general.changeCount
        skipRelayMonitorIfActive()
    }

    /// 主窗口和快捷面板的复制入口共用此规则。顺序由各窗口的现有选择模型决定。
    func copySelection(_ items: [ClipItem]) {
        guard !items.isEmpty else { return }
        let board = NSPasteboard.general
        board.clearContents()
        fill(board, withSelection: items)
        board.markAsPasteMemoWrite()
        lastChangeCount = board.changeCount
        skipRelayMonitorIfActive()
    }

    func fill(_ board: NSPasteboard, withSelection items: [ClipItem]) {
        if items.count == 1 {
            fill(board, with: items[0], targetApp: nil)
        } else if items.allSatisfy(\.hasFilePathContent) {
            let paths = items.flatMap { $0.content.components(separatedBy: "\n") }.filter { !$0.isEmpty }
            writeFileURLsToPasteboard(board, paths: paths)
        } else {
            board.setString(items.map(\.content).joined(separator: "\n"), forType: .string)
        }
    }

    /// 贴边条把卡片拖到别的 App 时的拖拽内容：和粘贴走同一套写入规则，拖出去和粘贴出去的
    /// 内容一致。先写进一个临时私有剪贴板，再把每一项的所有格式原样搬进拖拽项。
    /// 拖拽开始时还不知道会落到哪个 App，按通用目标处理（不走纯文本 App 的分支）。
    func pasteboardItemsForDrag(_ items: [ClipItem]) -> [NSPasteboardItem] {
        var result: [NSPasteboardItem] = []
        for item in items where !item.isGone {
            let scratch = NSPasteboard.withUniqueName()
            scratch.clearContents()
            fill(scratch, with: item, targetApp: nil)
            for source in scratch.pasteboardItems ?? [] {
                let copy = NSPasteboardItem()
                for type in source.types {
                    if let data = source.data(forType: type) { copy.setData(data, forType: type) }
                }
                if !copy.types.isEmpty { result.append(copy) }
            }
            scratch.releaseGlobally()
        }
        return result
    }

    /// 把条目的各种表示写进给定的剪贴板。粘贴（系统剪贴板）和贴边条拖拽（临时剪贴板）共用；
    /// 标记「PasteMemo 自己写的」、记 changeCount 这些只属于系统剪贴板的事由调用方做。
    func fill(_ pasteboard: NSPasteboard, with item: ClipItem, targetApp: NSRunningApplication?) {
        let textOnly = isTextOnlyApp(targetApp)
        let terminal = isTerminalApp(targetApp)

        // Text-only targets bypass the snapshot as before.
        if !textOnly, let snapshot = item.pasteboardSnapshot,
           restorePasteboardSnapshot(snapshot, to: pasteboard, content: item.content,
                                     richTextData: item.richTextData, richTextType: item.richTextType) {
            return
        }

        switch item.contentType {
        case .image:
            if textOnly {
                // Text-only app: terminal gets full path, editor gets filename
                if item.content != "[Image]" {
                    // File-based image: write file URLs FIRST so tool windows that accept
                    // file drops (e.g. IDEA project tree) can paste the file, then add the
                    // filename string so editor buffers paste text. setString doesn't clear
                    // existing types, so both coexist on the pasteboard.
                    writeFilePathsToPasteboard(pasteboard, content: item.content)
                    if terminal {
                        pasteboard.setString(item.content, forType: .string)
                    } else if let names = filenamesFromContent(item.content) {
                        pasteboard.setString(names, forType: .string)
                    }
                } else if let data = item.imageBytesForExport() {
                    // Raw image into a text-only app — hand back the verbatim original
                    // (never the thumbnail), same as the general path below.
                    if let image = NSImage(data: data) {
                        pasteboard.writeObjects([image])
                    } else {
                        pasteboard.setData(data, forType: .png)
                    }
                }
            } else {
                // writeObjects clears the pasteboard on each call, so combine URLs + image into a
                // single writeObjects invocation. Otherwise the URL disappears and apps like Word
                // fall back to pasting the filename string instead of embedding the image.
                let paths: [String] = item.content == "[Image]"
                    ? []
                    : item.content.components(separatedBy: "\n").filter { !$0.isEmpty }
                let hasFiles = !paths.isEmpty

                // For file-backed clips we re-read the original file at paste time so
                // pixel-only targets (Claude Code, Slack, browsers, Electron apps that
                // can't follow a file URL) get the full original image rather than the
                // small thumbnail kept in storage. Falls back to the stored bytes if
                // the source file is gone or oversized.
                let pasteImageData = item.imageBytesForExport()

                var writables: [NSPasteboardWriting] = paths.map { URL(fileURLWithPath: $0) as NSURL }
                if let data = pasteImageData, let image = NSImage(data: data) {
                    writables.append(image)
                }
                if !writables.isEmpty {
                    pasteboard.writeObjects(writables)
                }

                // Legacy file-names pboard type for apps that still read it.
                if hasFiles {
                    let pboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
                    pasteboard.setPropertyList(paths, forType: pboardType)
                }
                // Raw bytes for apps that don't read NSImage.
                if writables.first(where: { $0 is NSImage }) == nil,
                   let data = pasteImageData {
                    pasteboard.setData(data, forType: .png)
                }
                // Text fallback filename for unknown apps.
                if hasFiles, let names = filenamesFromContent(item.content) {
                    pasteboard.setString(names, forType: .string)
                }
            }
        case .file, .video, .audio, .document, .archive, .application:
            if textOnly {
                // Terminal: paste full path; Editor: paste filename
                if terminal {
                    pasteboard.setString(item.content, forType: .string)
                } else if let names = filenamesFromContent(item.content) {
                    pasteboard.setString(names, forType: .string)
                }
            } else {
                writeFilePathsToPasteboard(pasteboard, content: item.content)
                // Add text fallback for unknown apps
                if let names = filenamesFromContent(item.content) {
                    pasteboard.setString(names, forType: .string)
                }
            }
        case .mixed:
            let paths = item.resolvedFilePaths
            let hasFiles = !paths.isEmpty
            let hasImage = item.imageData != nil
            let textContent = item.content
            let hasText = !textContent.isEmpty && textContent != "[Mixed]"

            if textOnly {
                // Plain-text-only targets get the best textual representation available.
                if hasText {
                    pasteboard.setString(textContent, forType: .string)
                } else if hasFiles {
                    if terminal {
                        pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
                    } else if let names = filenamesFromContent(paths.joined(separator: "\n")) {
                        pasteboard.setString(names, forType: .string)
                    }
                }
                // No image handling for text-only apps — they can't accept it.
            } else {
                // General targets: expose every representation so the target app can pick what it reads.
                // NSPasteboard.writeObjects internally preserves previously-written content when followed
                // by setData/setString, but earlier setData calls are cleared by subsequent writeObjects.
                // Therefore: do writeObjects first (combined), then setData/setString as additive layers.
                var writables: [NSPasteboardWriting] = []
                if hasFiles {
                    writables.append(contentsOf: paths.map { URL(fileURLWithPath: $0) as NSURL })
                }
                if hasImage, let data = item.imageData, let image = NSImage(data: data) {
                    writables.append(image)
                }
                if !writables.isEmpty {
                    pasteboard.writeObjects(writables)
                }
                // Legacy NSFilenamesPboardType for file-aware apps that still read the old type.
                if hasFiles {
                    let pboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
                    pasteboard.setPropertyList(paths, forType: pboardType)
                }
                // Raw image bytes for apps that don't read NSImage.
                if hasImage, let data = item.imageData, NSImage(data: data) == nil {
                    pasteboard.setData(data, forType: .png)
                }
                // Text + rich text layer (setString/setData are additive).
                if hasText {
                    pasteboard.setString(textContent, forType: .string)
                } else if hasFiles, let names = filenamesFromContent(paths.joined(separator: "\n")) {
                    pasteboard.setString(names, forType: .string)
                }
                if let rtfData = item.richTextData {
                    writeRichTextData(rtfData, type: item.richTextType, to: pasteboard)
                }
            }
        default:
            // writeObjects clears the pasteboard, so image (if present) goes first, then string/rtf are additive.
            // Skip image write for `.link` clips — `imageData` on a link is a
            // pre-decoded preview for base64 `data:image/...` URIs; the user's
            // copy intent is the URI string, so paste must hand back exactly that.
            if item.contentType != .link, let imgData = item.imageData {
                if let image = NSImage(data: imgData) {
                    pasteboard.writeObjects([image])
                } else {
                    pasteboard.setData(imgData, forType: .png)
                }
            }
            pasteboard.setString(item.content, forType: .string)
            if let rtfData = item.richTextData {
                writeRichTextData(rtfData, type: item.richTextType, to: pasteboard)
            }
        }
    }

    func writeFileURLsToPasteboard(_ pasteboard: NSPasteboard, paths: [String]) {
        // Use both modern writeObjects and legacy NSFilenamesPboardType for max compatibility
        let urls = paths.map { URL(fileURLWithPath: $0) as NSURL }
        pasteboard.writeObjects(urls)
        let pboardType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        pasteboard.setPropertyList(paths, forType: pboardType)
    }

    private func writeFilePathsToPasteboard(_ pasteboard: NSPasteboard, content: String) {
        let paths = content.components(separatedBy: "\n").filter { !$0.isEmpty }
        writeFileURLsToPasteboard(pasteboard, paths: paths)
    }

    /// Code editors / IDEs — pure text environments that get filenames for files. Together with
    /// the terminals (`TerminalApps`, which get full paths) they're the text-only targets: no file
    /// URLs or image data replayed from a snapshot. Editors can't accept those either.
    private static let EDITOR_APPS: Set<String> = [
        "com.apple.dt.Xcode",            // Xcode
        "com.google.android.studio",     // Android Studio
        "com.sublimetext.4",             // Sublime Text
        "com.sublimetext.3",
        "com.microsoft.VSCode",          // VS Code
        "com.jetbrains.intellij",        // IntelliJ IDEA
        "com.jetbrains.intellij.ce",
        "com.jetbrains.WebStorm",
        "com.jetbrains.pycharm",
        "com.jetbrains.pycharm.ce",
        "com.jetbrains.goland",
        "com.jetbrains.CLion",
        "com.jetbrains.PhpStorm",
        "com.jetbrains.rubymine",
        "com.jetbrains.rider",
        "com.jetbrains.AppCode",
        "com.jetbrains.fleet",
        "dev.zed.Zed",                   // Zed
        "com.panic.Nova",                // Nova
        "com.barebones.bbedit",          // BBEdit
        "abnerworks.Typora",             // Typora
        "com.cursor.Cursor",             // Cursor
        "com.macromates.TextMate",       // TextMate
        "com.coteditor.CotEditor",       // CotEditor
        "com.neovide.neovide",           // Neovide
        "com.qvacua.VimR",              // VimR
        "com.codeium.windsurf",          // Windsurf
        "com.trae.Trae",                 // Trae
    ]

    /// Paste multiple items in display order via sequential Cmd+V operations.
    /// Consecutive file items are merged into one paste; each text/image gets its own paste to preserve formatting.
    /// IM apps: can receive files but need rich text downgraded.
    private static let IM_APPS: Set<String> = [
        "com.tencent.xinWeChat",          // WeChat
        "com.tencent.qq",                 // QQ
        "com.alibaba.DingTalkMac",        // DingTalk (older builds)
        "5ZSL2CJU2T.com.dingtalk.mac",    // DingTalk
        "com.electron.lark",              // Feishu/Lark
        "com.apple.iChat",               // Messages
        "com.microsoft.teams2",           // Teams
        "com.tinyspeck.slackmacgap",      // Slack
        "ru.keepcoder.Telegram",          // Telegram
        "com.discord.Discord",            // Discord
        "net.whatsapp.WhatsApp",          // WhatsApp
        "org.whispersystems.signal-desktop", // Signal
        "jp.naver.line.mac",              // Line
        "us.zoom.xos",                    // Zoom
    ]

    /// Apps that don't handle rich text paste well (text-only apps and IM apps) — downgrade to
    /// plain text for merging.
    private func shouldDowngradeRichText(targetApp: NSRunningApplication?) -> Bool {
        guard let bundleID = targetApp?.bundleIdentifier else { return false }
        return isTextOnlyApp(targetApp) || Self.IM_APPS.contains(bundleID)
    }

    private func isIMApp(_ targetApp: NSRunningApplication?) -> Bool {
        guard let bundleID = targetApp?.bundleIdentifier else { return false }
        return Self.IM_APPS.contains(bundleID)
    }

    /// Whether the target app is a text-only environment (a terminal or an editor) that cannot
    /// accept file URLs or image data.
    private func isTextOnlyApp(_ targetApp: NSRunningApplication?) -> Bool {
        guard let bundleID = targetApp?.bundleIdentifier else { return false }
        return TerminalApps.shared.contains(bundleID) || Self.EDITOR_APPS.contains(bundleID)
    }

    /// Whether the target app is a terminal — terminals get full file path, editors get filename.
    /// The list is editable in Settings, see `TerminalApps`.
    private func isTerminalApp(_ targetApp: NSRunningApplication?) -> Bool {
        guard let bundleID = targetApp?.bundleIdentifier else { return false }
        return TerminalApps.shared.contains(bundleID)
    }

    func pasteMultiple(_ items: [ClipItem], forceNewLine: Bool = false, targetApp: NSRunningApplication? = nil) {
        let imagesAsFiles = targetApp?.bundleIdentifier.map(FileURLPaste.targetBundleIDs.contains) ?? false
        if imagesAsFiles, let paths = FileURLPaste.filePaths(for: items) {
            pasteFilesAtOnce(paths, forceNewLine: forceNewLine, targetPid: targetApp?.processIdentifier)
            return
        }

        let downgrade = shouldDowngradeRichText(targetApp: targetApp)
        let textOnly = isTextOnlyApp(targetApp)
        let terminal = isTerminalApp(targetApp)
        let ungrouped = buildPasteGroups(items, downgradeRichText: downgrade, imagesAsFiles: imagesAsFiles)
        // A chat input should end up the way pasting one at a time by hand leaves it: no
        // breaks between pieces. Elsewhere text gets its own lines.
        let groups = isIMApp(targetApp) ? ungrouped : Self.insertingLineBreaks(ungrouped)

        SoundManager.playPaste()
        let targetPid = targetApp?.processIdentifier
        Task { @MainActor in
            for (index, group) in groups.enumerated() {
                if index > 0 {
                    try? await Task.sleep(for: .milliseconds(150))
                }

                let pasteboard = NSPasteboard.general

                switch group {
                case .clipItem(let item):
                    // Delegate to the single-item pipeline, which already knows about snapshots,
                    // mixed content, terminal/text-only overrides, etc.
                    writeToPasteboard(item, targetApp: targetApp)
                case .files(let paths):
                    pasteboard.clearContents()
                    if textOnly {
                        // Terminal: full paths; Editor: filenames
                        let text = terminal
                            ? paths.joined(separator: "\n")
                            : paths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: "\n")
                        pasteboard.setString(text, forType: .string)
                    } else {
                        writeFileURLsToPasteboard(pasteboard, paths: paths)
                    }
                case .text(let content, let rtfData, let rtfType):
                    pasteboard.clearContents()
                    pasteboard.setString(content, forType: .string)
                    if let rtfData {
                        writeRichTextData(rtfData, type: rtfType, to: pasteboard)
                    }
                case .image(let data):
                    pasteboard.clearContents()
                    if let image = NSImage(data: data) {
                        pasteboard.writeObjects([image])
                    } else {
                        pasteboard.setData(data, forType: .png)
                        pasteboard.setData(data, forType: .tiff)
                    }
                }

                pasteboard.markAsPasteMemoWrite()
                lastChangeCount = pasteboard.changeCount
                skipRelayMonitorIfActive()
                try? await Task.sleep(for: PASTE_SIMULATION_DELAY)
                simulateCommandV(targetPid: targetPid)

                if let targetPid, index < groups.count - 1 || forceNewLine {
                    await waitForTargetToCatchUp(targetPid)
                }
            }
            if forceNewLine {
                if targetPid == nil { try? await Task.sleep(for: .milliseconds(100)) }
                simulateReturn(targetPid: targetPid)
            }
        }
    }

    /// Every item as a file, all in one pasteboard write and one ⌘V — see `FileURLPaste`.
    private func pasteFilesAtOnce(_ paths: [String], forceNewLine: Bool, targetPid: pid_t?) {
        SoundManager.playPaste()
        Task { @MainActor in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            writeFileURLsToPasteboard(pasteboard, paths: paths)
            pasteboard.markAsPasteMemoWrite()
            lastChangeCount = pasteboard.changeCount
            skipRelayMonitorIfActive()
            try? await Task.sleep(for: PASTE_SIMULATION_DELAY)
            simulateCommandV(targetPid: targetPid)
            if forceNewLine {
                if let targetPid { await waitForTargetToCatchUp(targetPid) }
                simulateReturn(targetPid: targetPid)
            }
        }
    }

    /// Wait until the target's main thread answers an accessibility request. Apps handle a paste
    /// on that thread, so an answer means it has worked through what was queued before — our ⌘V
    /// included — and the next pasteboard write won't land under a paste still pending (WeChat
    /// pasted the next group twice and lost the earlier one). A second request after a pause
    /// covers work the paste queued right behind itself, like inserting an image. A busy target
    /// is waited on, an idle one costs about the pause; bounded so a hung one can't stall us.
    private func waitForTargetToCatchUp(_ pid: pid_t) async {
        for pause in [Duration.zero, TARGET_SETTLE_PAUSE] {
            try? await Task.sleep(for: pause)
            await Task.detached(priority: .userInitiated) {
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, TARGET_CATCH_UP_TIMEOUT)
                var focused: CFTypeRef?
                _ = AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused)
            }.value
        }
    }

    /// Line breaks between paste groups, written as text — never a synthetic Return: in a chat
    /// input Return sends, and no app list can tell which inputs those are (a stale bundle ID
    /// once sent DingTalk's first image on its own). A break goes wherever text meets anything
    /// else; images and files next to each other stay on one line. It's folded into a
    /// neighbouring plain-text group when there is one, otherwise pasted as its own "\n".
    /// Known chat apps skip this altogether — see `pasteMultiple`.
    static func insertingLineBreaks(_ groups: [PasteGroup]) -> [PasteGroup] {
        var result: [PasteGroup] = []
        for group in groups {
            guard let previous = result.last, !(previous.isMedia && group.isMedia) else {
                result.append(group)
                continue
            }
            if case .text(let content, nil, _) = previous {
                result[result.count - 1] = .text(content + "\n", richTextData: nil, richTextType: nil)
                result.append(group)
            } else if case .text(let content, nil, _) = group {
                result.append(.text("\n" + content, richTextData: nil, richTextType: nil))
            } else {
                result.append(.text("\n", richTextData: nil, richTextType: nil))
                result.append(group)
            }
        }
        return result
    }

    enum PasteGroup {
        case files([String])
        case text(String, richTextData: Data?, richTextType: String?)
        case image(Data)
        /// Full-fidelity single-item group — defer to `writeToPasteboard(item)` so the single-clip
        /// pipeline (snapshot restore, mixed handling, etc.) is reused verbatim instead of
        /// reimplemented here. Prevents drift between single-paste and multi-paste behaviour.
        case clipItem(ClipItem)

        var isMedia: Bool {
            switch self {
            case .files, .image: true
            case .text, .clipItem: false
            }
        }
    }

    /// Group consecutive same-type items: files merge; texts and images each get their own group to preserve formatting.
    /// `imagesAsFiles`: a raw image with a saved original goes out as that file (merging with
    /// neighbouring files) rather than as image data — see `FileURLPaste`.
    private func buildPasteGroups(_ items: [ClipItem], downgradeRichText: Bool = false, imagesAsFiles: Bool = false) -> [PasteGroup] {
        var groups: [PasteGroup] = []
        for item in items {
            // Items carrying a pasteboard snapshot or multi-representation (.mixed) content
            // must go through the single-paste pipeline — their bytes can't be meaningfully
            // inlined into a PasteGroup.text without garbling binary data (e.g. RTFD bytes
            // getting treated as a utf8 string).
            if (item.pasteboardSnapshot != nil && !downgradeRichText) || item.contentType == .mixed {
                groups.append(.clipItem(item))
                continue
            }
            let originalFile = imagesAsFiles && item.contentType == .image && item.content == "[Image]"
                ? item.sourceImageFileURL?.path : nil
            if isFileBasedContent(item) || originalFile != nil {
                let paths = originalFile.map { [$0] } ?? item.content.components(separatedBy: "\n").filter { !$0.isEmpty }
                if case .files = groups.last {
                    if case .files(let existing) = groups.last {
                        groups[groups.count - 1] = .files(existing + paths)
                    }
                } else {
                    groups.append(.files(paths))
                }
            } else if item.contentType == .image, item.content == "[Image]", let data = item.imageBytesForExport() {
                // Multi-paste of a raw image: hand back the verbatim original, never the thumbnail.
                groups.append(.image(data))
            } else if item.richTextData != nil, !downgradeRichText {
                // Rich text: separate group to preserve formatting
                groups.append(.text(item.content, richTextData: item.richTextData, richTextType: item.richTextType))
            } else {
                // Plain text: merge consecutive plain texts
                if case .text(let existing, nil, nil) = groups.last {
                    groups[groups.count - 1] = .text(existing + "\n" + item.content, richTextData: nil, richTextType: nil)
                } else {
                    groups.append(.text(item.content, richTextData: nil, richTextType: nil))
                }
            }
        }
        return groups
    }

    private func isFileBasedContent(_ item: ClipItem) -> Bool {
        item.contentType.isFileBased && !(item.contentType == .image && item.content == "[Image]")
    }

    func pasteMultipleAsPlainText(_ items: [ClipItem], targetApp: NSRunningApplication? = nil) {
        let merged = items.map(\.content).joined(separator: "\n")
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(merged, forType: .string)
        pasteboard.markAsPasteMemoWrite()
        lastChangeCount = pasteboard.changeCount
        skipRelayMonitorIfActive()

        let targetPid = targetApp?.processIdentifier
        Task { @MainActor in
            try? await Task.sleep(for: PASTE_SIMULATION_DELAY)
            simulateCommandV(targetPid: targetPid)
        }
    }

    func pasteAsPlainText(_ item: ClipItem, targetApp: NSRunningApplication? = nil) {
        pasteAsPlainText(item.content, targetApp: targetApp)
    }

    /// Paste an arbitrary plain-text string into the frontmost app. Mirrors the
    /// `ClipItem` overload — used by "Paste OCR Text", where the pasted text is
    /// the recognized OCR result rather than the clip's own content.
    func pasteAsPlainText(_ text: String, targetApp: NSRunningApplication? = nil) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.markAsPasteMemoWrite()
        lastChangeCount = pasteboard.changeCount
        skipRelayMonitorIfActive()
        SoundManager.playPaste()

        let targetPid = targetApp?.processIdentifier
        Task { @MainActor in
            try? await Task.sleep(for: PASTE_SIMULATION_DELAY)
            simulateCommandV(targetPid: targetPid)
        }
    }

    private func skipRelayMonitorIfActive() {
        if RelayManager.shared.isActive {
            RelayManager.shared.skipMonitorNextChange()
        }
    }

    /// - Parameter targetApp: 已知粘贴目标时传入。合成键会用 `postToPid` 直接投递给
    ///   目标进程，**不依赖窗口服务器此刻把键盘路由给谁**——快捷面板延迟 orderOut 期间
    ///   面板仍名义上持有 key，走 HID tap 的 ⌘V 会落空（1.7.12-beta.2 粘贴延迟的根因：
    ///   面板等不到 resignKey，只能干等 300ms 兜底）。postToPid 零等待且路由确定。
    ///   不传则退回 HID tap（老路径，调用方需保证目标已持有键盘焦点）。
    func simulatePaste(forceNewLine: Bool = false, targetApp: NSRunningApplication? = nil) {
        let pid = targetApp?.processIdentifier
        simulateCommandV(targetPid: pid)

        let shouldNewLine = forceNewLine || UserDefaults.standard.bool(forKey: "addNewLineAfterPaste")
        if shouldNewLine {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                self.simulateReturn(targetPid: pid)
            }
        }
    }

    private func simulateCommandV(targetPid: pid_t? = nil) {
        // privateState: 合成事件的修饰位完全由我们指定，不会并入用户此刻按住的物理键
        // （全局热键释放时机、⌘1–9 置顶快粘、Ctrl 触发接力都可能还压着键）。
        let source = CGEventSource(stateID: .privateState)
        // V 按当前键盘布局取键码（Dvorak / Colemak / AZERTY 也得到 ⌘V，而非 ANSI V 槽的字符）。
        let vKeyCode = KeyboardLayout.virtualKeyForV()
        // ⌘ 是修饰键，键码与布局无关（kVK_Command = 0x37）。
        let cmdKeyCode: CGKeyCode = 0x37
        // 发「真实的 ⌘ 按下 → V 按下 → V 抬起 → ⌘ 抬起」四连事件（而不是只在 V 上挂 flag）。
        guard let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: cmdKeyCode, keyDown: true),
              let vDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true),
              let vUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false),
              let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: cmdKeyCode, keyDown: false) else { return }
        // flags 同时带「抽象 command 位」+「设备相关左⌘位」。.maskCommand 只是抽象修饰位，
        // 普通 macOS App 认它就够；但远程桌面 / 流式客户端（MS Remote Desktop、UU远程，issue #60）
        // 要把「具体哪个物理键被按」翻译到远程，读的是 device-dependent 位（NX_DEVICELCMDKEYMASK=0x8
        // 左⌘ / 0x10 右⌘）——只设抽象位时它们认为没有任何 ⌘ 被按，于是只收到裸 v（触发 Windows 拼音
        // V 模式）。加 0x8 后远程登记到左⌘按下 → 收到完整 ⌘V。真机验证有效（github.com/TermiT/Flycut#18,
        // 同样修好了 Maccy issue #365 的同源问题）。
        let cmdFlags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | DEVICE_LCMD_FLAG)
        cmdDown.flags = cmdFlags
        vDown.flags = cmdFlags
        vUp.flags = cmdFlags
        cmdUp.flags = []   // ⌘ 已抬起
        for event in [cmdDown, vDown, vUp, cmdUp] {
            if let targetPid {
                event.postToPid(targetPid)
            } else {
                event.post(tap: .cghidEventTap)
            }
        }
    }

    private func simulateReturn(targetPid: pid_t? = nil) {
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.localEventsSuppressionInterval = 0.0
        let returnCode: CGKeyCode = 0x24
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: returnCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: returnCode, keyDown: false) else { return }
        // 无目标时走 HID 层与 simulateCommandV 一致，确保「粘贴后回车」也能进远程桌面（issue #60）。
        for event in [keyDown, keyUp] {
            if let targetPid {
                event.postToPid(targetPid)
            } else {
                event.post(tap: .cghidEventTap)
            }
        }
    }

    func requestAccessibilityPermission() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    private func frontmostAppInfo() -> (name: String?, bundleID: String?) {
        let app = NSWorkspace.shared.frontmostApplication
        let bundleID = app?.bundleIdentifier ?? ""
        // Don't show PasteMemo as source app, but still allow capture
        let isPasteMemo = bundleID.contains("pastememo")
        return (isPasteMemo ? nil : app?.localizedName, bundleID)
    }

    // MARK: - Finder Integration

    func isFinderApp(_ app: NSRunningApplication?) -> Bool {
        app?.bundleIdentifier == "com.apple.finder"
    }

    enum FinderFolderLookup {
        case folder(URL)
        /// 刚弹过授权框，用户没允许（拒绝，或 60 秒内没点）。面板已经收起，调用方别再退回去
        /// 粘贴。
        case consentNotGranted
        /// 访达在限时内没回话。单独拎出来是为了让调用方提示用户，而不是退回去往访达里
        /// 粘图片数据——访达不收，等于按了回车什么都没发生。
        case notResponding
        case unavailable
    }

    /// 同步 Apple Event，调用方都在主线程，所以两头都不能无限等（#92）：
    /// - 还没授权时，访达收到事件要先等用户点系统的「允许控制访达」。授权框会被 .statusBar
    ///   层级的快捷面板盖住，用户看不到，主线程就干等到 AppleScript 默认的 120 秒超时。所以
    ///   发事件前先调 `beforeConsentPrompt` 收起面板，再同步等用户点：点了允许，这次粘贴
    ///   接着完成。上限 60 秒。
    /// - 已授权时限 3 秒，访达卡住（Spotlight 重建索引、LaunchServices 重启）也拖不死主线程。
    func getFinderSelectedFolder(beforeConsentPrompt: () -> Void) -> FinderFolderLookup {
        let consentPending = Self.finderAutomationConsentPending()
        if consentPending { beforeConsentPrompt() }
        let body = """
        tell application "Finder"
            if (count of windows) > 0 then
                set theSelection to selection
                if (count of theSelection) > 0 then
                    set firstItem to item 1 of theSelection
                    if class of firstItem is folder then
                        return POSIX path of (firstItem as alias)
                    else
                        return POSIX path of ((container of firstItem) as alias)
                    end if
                else
                    return POSIX path of ((target of front window) as alias)
                end if
            else
                return POSIX path of (desktop as alias)
            end if
        end tell
        """
        let script = "with timeout of \(consentPending ? 60 : 3) seconds\n\(body)\nend timeout"
        let failure: FinderFolderLookup = consentPending ? .consentNotGranted : .unavailable
        guard let appleScript = NSAppleScript(source: script) else { return failure }
        var error: NSDictionary?
        let result = appleScript.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? NSNumber)?.intValue
            return code == Int(errAETimeout) && !consentPending ? .notResponding : failure
        }
        guard let path = result.stringValue else { return failure }
        return .folder(URL(fileURLWithPath: path))
    }

    /// 只查不问：还没决定过「允许 PasteMemo 控制访达」时为 true。
    private static func finderAutomationConsentPending() -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
        return status == OSStatus(errAEEventWouldRequireUserConsent)
    }

    func saveImageToFolder(
        _ imageData: Data,
        folder: URL,
        preferredFilename: String? = nil
    ) -> URL? {
        let filename: String
        if let preferred = preferredFilename?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferred.isEmpty {
            filename = preferred
        } else {
            let ext = Self.sniffImageExtension(from: imageData)
            let timestamp = Int(Date().timeIntervalSince1970 * 1000)
            filename = "PasteMemo_\(timestamp).\(ext)"
        }

        let fileURL = Self.uniqueDestination(folder.appendingPathComponent(filename))

        do {
            try imageData.write(to: fileURL)
            return fileURL
        } catch {
            return nil
        }
    }

    /// Copies an existing image file to `folder` byte-for-byte. Used by the
    /// "save to Finder folder" smart paste for file-backed clips so the user
    /// gets the original file (correct dimensions, format, EXIF), not a
    /// re-encoded copy of the stored thumbnail.
    ///
    /// `FileManager.copyItem(at:to:)` does NOT follow symbolic links — it
    /// duplicates the link node itself, which is a tiny file containing the
    /// link's target path string (showing up as ~174 bytes via `ls`).
    /// Telegram's group container places the pasteboard file URL on a `.jpg`
    /// symlink that points to an extension-less real file, so naive copyItem
    /// silently produces a "174-byte image" that won't preview anywhere.
    /// Detect symlinks and use `Data(contentsOf:)` (which follows links via
    /// the kernel) so the destination holds the actual image bytes while
    /// preserving the original filename users see in their copy.
    func copyImageFileToFolder(sourceURL: URL, folder: URL) -> URL? {
        return Self.copyImageFileToFolder(sourceURL: sourceURL, folder: folder)
    }

    nonisolated static func copyImageFileToFolder(sourceURL: URL, folder: URL) -> URL? {
        let destURL = uniqueDestination(folder.appendingPathComponent(sourceURL.lastPathComponent))
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: sourceURL.path)
            if (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                let bytes = try Data(contentsOf: sourceURL)
                try bytes.write(to: destURL)
            } else {
                try FileManager.default.copyItem(at: sourceURL, to: destURL)
            }
            return destURL
        } catch {
            return nil
        }
    }

    /// Detect the saved file's extension from its actual bytes. Two layers:
    ///
    /// 1. **ImageIO** (`CGImageSourceGetType` → UTI → `preferredFilenameExtension`)
    ///    is the source of truth: it knows every image format the system can
    ///    decode (PNG, JPEG, HEIC, TIFF, BMP, GIF, WebP, AVIF, RAW, ICO, …)
    ///    and stays in sync with future OS additions. Use it first.
    ///
    /// 2. **Magic-byte fallback** runs only when ImageIO can't recognise the
    ///    bytes. Lets a corrupt/partial buffer still land with *something*
    ///    sensible. The final `"png"` default is for genuinely unknown bytes.
    ///
    /// Do NOT extend the fallback table when a new format shows up — if
    /// ImageIO decodes it, layer 1 already handles it. See CLAUDE.md
    /// "Swift 开发禁忌 #3 + 踩坑列表" for the regression history of hardcoded
    /// format whitelists (HEIC → JPEG → TIFF, issue #48).
    nonisolated static func sniffImageExtension(from data: Data) -> String {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let uti = CGImageSourceGetType(source) as String?,
           let ext = UTType(uti)?.preferredFilenameExtension {
            // UTType returns "jpeg" for JPEG bytes; users see "jpg" everywhere
            // else (Finder, screenshots, downloads). Normalise so we don't
            // start producing PasteMemo_<ts>.jpeg files where PasteMemo_<ts>.jpg
            // used to land.
            return ext == "jpeg" ? "jpg" : ext
        }

        let bytes = [UInt8](data.prefix(12))
        guard bytes.count >= 3 else { return "png" }
        if bytes.count >= 4, bytes[0] == 0x89, bytes[1] == 0x50,
           bytes[2] == 0x4E, bytes[3] == 0x47 { return "png" }
        if bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return "jpg" }
        if bytes.count >= 4, bytes[0] == 0x47, bytes[1] == 0x49,
           bytes[2] == 0x46, bytes[3] == 0x38 { return "gif" }
        if bytes.count >= 4,
           (bytes[0] == 0x4D && bytes[1] == 0x4D && bytes[2] == 0x00 && bytes[3] == 0x2A)
           || (bytes[0] == 0x49 && bytes[1] == 0x49 && bytes[2] == 0x2A && bytes[3] == 0x00) {
            return "tiff"
        }
        if bytes.count >= 12,
           Array(bytes[0..<4]) == [0x52, 0x49, 0x46, 0x46],
           Array(bytes[8..<12]) == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        if bytes.count >= 12,
           Array(bytes[4..<8]) == [0x66, 0x74, 0x79, 0x70] {
            let brand = String(bytes: Array(bytes[8..<12]), encoding: .ascii) ?? ""
            if ["heic", "heix", "hevc", "mif1", "msf1"].contains(brand) { return "heic" }
        }
        return "png"
    }

    /// Return a destination URL that doesn't collide with an existing file —
    /// `foo.jpg` → `foo 1.jpg` / `foo 2.jpg` etc.
    nonisolated private static func uniqueDestination(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let base = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        let folder = url.deletingLastPathComponent()
        for i in 1...999 {
            let candidate = folder.appendingPathComponent("\(base) \(i).\(ext)")
            if !fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return url
    }

    func saveTextToFolder(_ text: String, folder: URL, fileExtension: String = "txt") -> URL? {
        let timestamp = Int(Date().timeIntervalSince1970 * 1000)
        let filename = "PasteMemo_\(timestamp).\(fileExtension)"
        let fileURL = folder.appendingPathComponent(filename)

        do {
            try text.write(to: fileURL, atomically: true, encoding: .utf8)
            return fileURL
        } catch {
            return nil
        }
    }
}

// MARK: - ClipboardControllable

extension ClipboardManager: ClipboardControllable {
    var isMonitoringPaused: Bool { isPaused }

    func pauseMonitoring() {
        pauseMonitoring(persistent: true)
    }

    func resumeMonitoring() {
        resumeMonitoring(persistent: true)
    }

    func pauseMonitoring(persistent: Bool) {
        if persistent {
            guard isMonitoringEnabled else { return }
            isMonitoringEnabled = false
        } else {
            guard !isTemporarilyPaused else { return }
            isTemporarilyPaused = true
        }
    }

    func resumeMonitoring(persistent: Bool) {
        if persistent {
            guard !isMonitoringEnabled else { return }
            isMonitoringEnabled = true
        } else {
            guard isTemporarilyPaused else { return }
            isTemporarilyPaused = false
        }
    }

    func applyAutomationActions(_ actions: [RuleAction], processed: String, to item: ClipItem, writeBack: Bool, context: ModelContext) {
        // Text mutations only make sense on text-like content. For images/files,
        // `content` is a placeholder ("[Image]") or a file path — rewriting it (or
        // re-deriving the title from it) would corrupt the clip — so non-mergeable
        // types receive metadata actions only. (issue #71)
        if item.contentType.isMergeable {
            let textChanged = processed != item.content
            // For a write-back rule that changed the text, also drop the captured rich
            // text: we can't transform RTF, so the stored RTF would still carry the
            // original (e.g. the newlines the rule just stripped), and a panel paste of
            // this item would then disagree with the plain text we mirror to the live
            // pasteboard. Archive-only rules (writeBack off) keep their rich text as
            // before. (issue #62)
            if actions.contains(.stripRichText) || (writeBack && textChanged) {
                item.richTextData = nil
                item.richTextType = nil
                item.pasteboardSnapshot = nil
            } else if textChanged {
                item.pasteboardSnapshot = Self.snapshotPreservingText(of: item)
            }
            item.content = processed
            item.displayTitle = ClipItem.buildTitle(content: processed, contentType: item.contentType)
        }
        applyMetadataActions(actions, to: item, context: context)
    }

    private static func soundNames(in actions: [RuleAction]) -> [String] {
        actions.compactMap { if case .playSound(let name) = $0, !name.isEmpty { return name }; return nil }
    }

    /// Metadata actions live in `ActionExecutor`; kept as a forwarder so the capture
    /// path and existing tests keep one entry point.
    func applyMetadataActions(_ actions: [RuleAction], to item: ClipItem, context: ModelContext) {
        ActionExecutor.applyMetadata(actions, to: item, context: context)
    }

    /// Write plain text to the pasteboard as a PasteMemo-originated write: the
    /// capture pollers skip it instead of ingesting it as a fresh copy. Used by the
    /// `.clipboard` output mode.
    func writePlainText(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.markAsPasteMemoWrite()
        lastChangeCount = pasteboard.changeCount
        skipRelayMonitorIfActive()
    }

    /// When an automatic rule actually changes the text, mirror the processed text
    /// back onto the system pasteboard so an immediate ⌘V — which reads the live
    /// pasteboard, not PasteMemo's stored ClipItem — gets the transformed result.
    /// Without this, a "strip newlines" rule shows as applied yet ⌘V still pastes the
    /// original (issue #62). Rewrites as plain text, dropping any rich-text layer, so
    /// RTF-preferring apps (Word, Pages, …) can't paste the stale, untransformed
    /// version. `markAsPasteMemoWrite` makes the capture pollers skip this write
    /// instead of re-ingesting it as a fresh copy.
    private func mirrorTransformedTextToPasteboard(_ processed: String, original: String) {
        guard processed != original else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(processed, forType: .string)
        pasteboard.markAsPasteMemoWrite()
        lastChangeCount = pasteboard.changeCount
    }

    func upsertSmartGroup(name: String, context: ModelContext) {
        let descriptor = FetchDescriptor<SmartGroup>(predicate: #Predicate { $0.name == name })
        if let existing = try? context.fetch(descriptor).first {
            existing.count += 1
        } else {
            let maxOrder = (try? context.fetch(FetchDescriptor<SmartGroup>()))?.map(\.sortOrder).max() ?? -1
            let group = SmartGroup(name: name, sortOrder: maxOrder + 1)
            group.count = 1
            context.insert(group)
        }
    }

    func decrementSmartGroup(name: String, context: ModelContext) {
        let descriptor = FetchDescriptor<SmartGroup>(predicate: #Predicate { $0.name == name })
        guard let group = try? context.fetch(descriptor).first else { return }
        group.count = max(0, group.count - 1)
    }

    func recalculateAllGroupCounts(context: ModelContext) {
        guard let groups = try? context.fetch(FetchDescriptor<SmartGroup>()) else { return }
        for group in groups {
            let name = group.name
            let descriptor = FetchDescriptor<ClipItem>(predicate: #Predicate { $0.groupName == name })
            group.count = (try? context.fetchCount(descriptor)) ?? 0
        }
        try? context.save()
    }

    private func showAutomationConfirmation(ruleName: String, original: String, processed: String) -> Bool {
        let localizedName = ruleName.hasPrefix("automation.builtIn.") ? L10n.tr(ruleName) : ruleName

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 0),
            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: true
        )
        panel.title = L10n.tr("automation.confirm.title")
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = false

        var accepted = false

        let alert = NSAlert()
        alert.messageText = L10n.tr("automation.confirm.title")
        alert.informativeText = L10n.tr("automation.confirm.matched", localizedName)
            + "\n\n"
            + L10n.tr("automation.confirm.original") + "\n" + String(original.prefix(200))
            + "\n\n"
            + L10n.tr("automation.confirm.processed") + "\n" + String(processed.prefix(200))
        alert.alertStyle = .informational
        alert.addButton(withTitle: L10n.tr("automation.confirm.apply"))
        alert.addButton(withTitle: L10n.tr("automation.confirm.keep"))

        // Bring alert to front without activating the full app
        NSApp.activate(ignoringOtherApps: true)
        accepted = alert.runModal() == .alertFirstButtonReturn

        return accepted
    }
}
