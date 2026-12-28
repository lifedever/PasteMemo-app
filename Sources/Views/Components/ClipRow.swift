import SwiftUI
import AVFoundation

/// The whole list enters shortcut mode together, even rows beyond ⌘9.
enum ClipRowAccessory {
    case time
    case shortcut(Int?)
}

/// 列表只同步读取缓存。未命中时复用后台缩略图任务，避免首屏连续解码阻塞标签动画。
struct RowImageThumbnail: View {
    let data: Data
    let key: String
    let size: CGFloat
    @State private var loaded: NSImage?

    var body: some View {
        Group {
            if let image = loaded ?? ImageCache.shared.cachedThumbnail(for: key, size: 36) {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo").foregroundStyle(.secondary)
                    .task {
                        await ImageCache.shared.thumbnailTask(for: data, key: key, size: 36).value
                        guard !Task.isCancelled else { return }
                        loaded = ImageCache.shared.cachedThumbnail(for: key, size: 36)
                    }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }
}

/// Shared clip row used by both QuickPanel and MainWindow
struct ClipRow: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.studioAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let badgeBackground = Color(white: 0.40)
    let item: ClipItem
    var isSelected: Bool = false
    var titleWeight: Font.Weight?
    var showThumbnail: Bool = true
    var groupIcon: String?
    enum Layout { case standard, quick, compact }
    var layout: Layout = .standard
    var searchText: String = ""
    private var compact: Bool { layout == .compact }
    var accessory: ClipRowAccessory = .time
    var showsInlineSource = false
    @AppStorage(OCRTaskCoordinator.enableOCRKey) private var ocrEnabled = true
    @AppStorage("imageLinkPreviewEnabled") private var imageLinkPreviewEnabled = true
    @AppStorage("offlineModeEnabled") private var offlineModeEnabled = false
    @State private var dataURIThumbnailImage: NSImage?
    /// 副行计量的成品文案；nil = 还没算完，或这条不够格显示。
    @State private var metricsText: String?
    @ObservedObject private var languageManager = LanguageManager.shared

    var body: some View {
        if item.isGone {
            EmptyView()
        } else {
            HStack(spacing: compact ? 13 : 10) {
                if showThumbnail {
                    ZStack(alignment: .topLeading) {
                        thumbnail
                            .scaleEffect(isSelected && !reduceMotion ? 1.04 : 1)
                            .animation(reduceMotion ? nil : .timingCurve(0.19, 0.96, 0.33, 1.42, duration: 0.27), value: isSelected)
                            .overlay(alignment: .bottomTrailing) {
                                if !compact, item.agentSource != nil || item.smsMessageText != nil {
                                    Text(verbatim: item.agentSource != nil ? "AI" : "OTP")
                                        .font(.system(size: 8, weight: .semibold, design: .rounded))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 4)
                                        .padding(.vertical, 1)
                                        .background(Self.badgeBackground, in: Capsule())
                                }
                            }
                    }
                }

                if compact {
                    HStack(spacing: 13) {
                        Text(displayTitle)
                            .font(.system(size: 15, weight: .regular))
                            .tracking(0.075)
                            .lineLimit(1)

                        if ocrEnabled, item.matchesOCROnly(searchText: searchText) {
                            ocrBadge
                        }

                        if showsInlineSource, let source = item.sourceApp {
                            Text(source).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
                        }
                        Spacer(minLength: 0)
                        if item.isPinned {
                            Image(systemName: "pin.fill").font(.system(size: 12))
                                .foregroundStyle(accent.ink(dark: scheme == .dark))
                        }
                        switch accessory {
                        case .time:
                            Text(formatTimeAgo(item.lastUsedAt))
                                .font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
                                .fixedSize()
                        case let .shortcut(index?): shortcutBadge(index)
                        case .shortcut(nil): EmptyView()
                        }
                    }
                } else {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(displayTitle)
                                .font(.system(size: 14,
                                              weight: titleWeight ?? (isSelected ? .semibold : .medium)))
                                .lineLimit(1)

                            if ocrEnabled, item.matchesOCROnly(searchText: searchText) {
                                ocrBadge
                            }

                            Spacer(minLength: 2)
                            if item.isPinned {
                                Image(systemName: "pin.fill").font(.system(size: 11))
                                    .foregroundStyle(accent.ink(dark: scheme == .dark))
                            }
                            switch accessory {
                            case .time:
                                Text(formatTimeAgo(item.lastUsedAt))
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .fixedSize()
                            case let .shortcut(index?):
                                shortcutBadge(index)
                            case .shortcut(nil):
                                EmptyView()
                            }
                        }
                        .frame(height: 20)

                        HStack(spacing: 4) {
                            if let app = item.sourceApp {
                                Text(app).lineLimit(1).layoutPriority(1)
                            }

                            if let excerpt = textExcerpt {
                                if item.sourceApp != nil { Text("·") }
                                Text(excerpt).lineLimit(1)
                            } else if let metricsText, item.sourceApp == nil || item.contentType == .text {
                                if item.sourceApp != nil { Text("·") }
                                Text(metricsText)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            if layout == .standard, let groupName = item.groupName, !groupName.isEmpty {
                                Spacer().frame(width: 2)
                                Image(systemName: groupIcon ?? "folder")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.tertiary)
                                Text(groupName)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer(minLength: 2)
                        }
                        .frame(height: 17)
                        .font(.system(size: 11.8))
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .task(id: metricsKey) { await loadMetrics() }
        }
    }

    private func shortcutBadge(_ index: Int) -> some View {
        Text("⌘\(index)")
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .fixedSize()
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: - Row metrics

    /// 重算触发键兼缓存键。**这里是每帧每行都会求值的位置**，所以只碰
    /// itemID / displayTitle 这类短字段，绝不碰 `content`——理由见
    /// `ClipRowMetrics.Key` 的注释。
    private var textExcerpt: String? {
        guard item.contentType == .text, !item.isSensitive, item.smsMessageText == nil else { return nil }
        let lines = item.content.prefix(256).split(whereSeparator: \.isNewline)
        return lines.dropFirst().first.map(String.init)
    }

    private var metricsKey: ClipRowMetrics.Key {
        ClipRowMetrics.Key(
            itemID: item.itemID,
            titleSnapshot: item.displayTitle ?? "",
            language: languageManager.current
        )
    }

    /// 副行的计量文案：文本/代码看字数行数，图片看尺寸体积，链接看域名。
    /// 一律在 `.task` 里算好存进 `metricsText`，body 只负责读。
    private func loadMetrics() async {
        // compact 单行列表刻意保持干净；敏感条目连内容长度都不该泄露。
        guard !compact, !item.isGone, !item.isSensitive else {
            metricsText = nil
            return
        }
        let key = metricsKey
        if let cached = ClipMetricsCache.shared.cachedLabel(forKey: key) {
            metricsText = cached
            return
        }
        let label: String?
        switch item.contentType {
        case .text, .code:
            label = await measureText()
        case .image:
            label = await measureImage()
        case .link:
            label = linkLabel()
        default:
            label = nil
        }
        guard !Task.isCancelled else { return }
        ClipMetricsCache.shared.setLabel(label, forKey: key)
        metricsText = label
    }

    private func measureText() async -> String? {
        // 取字符串本身是廉价的（桥接是惰性的）；一切遍历都留给后台线程，
        // 长度判定也一样——`utf8.count` 在桥接态下同样是 O(n)。
        let content = item.content
        guard let metrics = await ClipMetricsWorker.shared.measureText(content) else { return nil }
        return ClipRowMetrics.label(for: metrics)
    }

    private func measureImage() async -> String? {
        let title = item.displayTitle
        guard let metrics = await ClipRowMetrics.originalImage(for: item) else { return nil }
        // raw 截图的标题已经是 `Image (W×H)`，副行再报一遍尺寸是重复。
        let titleHasDims = title?.contains("\(metrics.width)×\(metrics.height)") ?? false
        return ClipRowMetrics.label(for: metrics, includeDimensions: !titleHasDims)
    }

    private func linkLabel() -> String? {
        // 域名只在标题显示网页标题时才有信息量：标题本身就是 URL 原文时
        // （用户开了 showLinkURL，或这条压根没抓到 linkTitle）副行再报一遍域名
        // 就是重复。条件与 `displayTitle` 选用 linkTitle 的条件保持一致。
        guard !showLinkURL, let linkTitle = item.linkTitle, !linkTitle.isEmpty else { return nil }
        return ClipRowMetrics.linkHost(item.content)
    }

    // MARK: - Thumbnail

    /// Thumbnail edge length — shrinks in compact so rows can pack tighter.
    private var thumbSize: CGFloat { compact ? 26 : 33 }

    // Keep the icon slot aligned with media, without a tile behind the glyph.
    private func typeTile(_ glyph: some View) -> some View {
        glyph
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .frame(width: thumbSize, height: thumbSize)
    }

    @State private var videoThumb: NSImage?

    @ViewBuilder
    private var thumbnail: some View {
        if item.isGone {
            EmptyView()
        } else if item.isSensitive {
            sensitiveThumbnail
        } else if item.contentType == .video, !item.content.contains("\n") {
            videoThumbnail
        } else if item.contentType == .image, let data = item.imageData {
            RowImageThumbnail(data: data, key: item.itemID, size: thumbSize)
                .id(item.itemID)
                .overlay(alignment: .bottomTrailing) {
                    if !compact, item.isMultiFileImage {
                        multiFileCountBadge.offset(x: 2, y: 2)
                    } else {
                        imageFormatBadge
                    }
                }
        } else if item.contentType == .link, imageLinkPreviewEnabled,
                  let data = item.imageData,
                  let img = ImageCache.shared.thumbnail(for: data, key: item.itemID) {
            // Fast path: data URI links pre-decoded at capture time keep the
            // bytes in `imageData`, so we render synchronously
            // instead of decoding the multi-megabyte URI string on every appearance.
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: thumbSize, height: thumbSize)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .bottomTrailing) { imageFormatBadge }
        } else if item.contentType == .link, imageLinkPreviewEnabled,
                  DataImageURI.isBase64DataImageURI(item.content) {
            // Legacy fallback: pre-existing data URI clips ingested before the
            // `imageData` pre-decode. Async-decode the URI string so the main
            // thread doesn't block on multi-MB base64.
            Group {
                if let img = dataURIThumbnailImage {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: thumbSize, height: thumbSize)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(alignment: .bottomTrailing) { imageFormatBadge }
                } else {
                    linkFaviconThumbnail
                }
            }
            .task(id: item.itemID) {
                let key = item.itemID
                if let cached = ImageCache.shared.cachedThumbnail(for: key, size: 36) {
                    dataURIThumbnailImage = cached
                    return
                }
                dataURIThumbnailImage = nil
                let content = item.content
                let image = await Task.detached(priority: .userInitiated) {
                    guard let data = DataImageURI.decodedImageData(from: content) else { return nil as NSImage? }
                    return ImageCache.shared.thumbnail(for: data, key: key, size: 36)
                }.value
                guard !Task.isCancelled, let image else { return }
                dataURIThumbnailImage = image
            }
        } else if item.contentType == .link, imageLinkPreviewEnabled, !offlineModeEnabled,
                  LinkMetadataFetcher.isImageURL(item.content) {
            if let url = URL(string: item.content) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: thumbSize, height: thumbSize)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(alignment: .bottomTrailing) { imageFormatBadge }
                    default:
                        linkFaviconThumbnail
                    }
                }
            } else {
                linkFaviconThumbnail
            }
        } else if item.contentType == .link {
            linkFaviconThumbnail
        } else if item.contentType == .color, let parsed = ColorConverter.parse(item.content) {
            RoundedRectangle(cornerRadius: compact ? 7 : 9)
                .fill(Color(nsColor: parsed.nsColor))
                .frame(width: thumbSize, height: thumbSize)
                .shadow(color: .black.opacity(0.14), radius: 2, y: 1)
        } else if item.contentType.isFileBased, item.contentType != .image, !item.content.contains("\n") {
            let path = item.content.components(separatedBy: "\n").first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let icon = isDirectory(path) && !path.hasSuffix(".app")
                ? NSWorkspace.shared.icon(for: .folder)
                : ImageCache.shared.fileIcon(forPath: path)
            fileThumbnail(icon)
        } else if isMultiFile {
            let paths = item.content.components(separatedBy: "\n").filter { !$0.isEmpty }
            let firstPath = paths.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            ZStack(alignment: .bottomTrailing) {
                fileThumbnail(ImageCache.shared.fileIcon(forPath: firstPath))
                if !compact {
                    multiFileCountBadge
                        .offset(x: 2, y: 2)
                }
            }
        } else if let data = item.imageData,
                  let img = ImageCache.shared.thumbnail(for: data, key: item.itemID) {
            Image(nsImage: img)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: thumbSize, height: thumbSize)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .bottomTrailing) { imageFormatBadge }
        } else if item.contentType == .code {
            typeTile(Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: compact ? 16 : 15, weight: .regular)))
                .help(item.resolvedCodeLanguage?.displayName ?? item.contentType.label)
        } else if item.contentType == .text || item.contentType == .email {
            typeTile(Text(item.richTextData != nil ? "R" : "T")
                .font(.system(size: compact ? 20 : 18, weight: .regular, design: .serif)))
        } else {
            fileIconThumb(thumbnailIcon)
        }
    }

    @ViewBuilder
    private var imageFormatBadge: some View {
        if !compact, let label = resolvedImageFormatLabel {
            Text(label)
                .font(.system(size: 8, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(.black.opacity(0.55), in: Capsule())
        }
    }

    private var resolvedImageFormatLabel: String? {
        // Data URI image: parse MIME from header (cheap, no decode).
        if DataImageURI.isDataImageURI(item.content) {
            return DataImageURI.formatLabel(in: item.content)
        }
        // File-backed image: derive from path extension (cheap, no data read).
        if item.content != "[Image]", !item.content.isEmpty {
            let firstPath = item.content.components(separatedBy: "\n").first ?? ""
            if let label = imageFormatLabel(forPath: firstPath) { return label }
        }
        // Raw clipboard image cached to disk: derive from the cache file's extension —
        // `imageData` is now a JPEG thumbnail, so sniffing it would mislabel the original.
        if let cached = item.originalImageFilePath {
            if let label = imageFormatLabel(forPath: cached) { return label }
        }
        // Legacy raw clip (full original still inline): sniff magic bytes from the stored bytes.
        if let data = item.imageData {
            return imageFormatLabel(fromData: data)
        }
        return nil
    }

    private func fileThumbnail(_ icon: NSImage) -> some View {
        Image(nsImage: icon)
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: thumbSize, height: thumbSize)
            .grayscale(1)
            // Keep white document icons visible on a light list, even in the compact layout.
            .colorMultiply(scheme == .light ? Color(white: 0.82) : .white)
    }

    @ViewBuilder
    private func fileIconThumb(_ icon: FileIconInfo) -> some View {
        ZStack(alignment: .bottom) {
            typeTile(Image(systemName: icon.symbol)
                .font(.system(size: compact ? 12 : 14)))
            if let badge = icon.badge, !compact {
                Text(badge)
                    .font(.system(size: 7, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1)
                    .background(Color.gray.opacity(0.85), in: Capsule())
                    .offset(y: -3)
            }
        }
    }

    @ViewBuilder
    private var linkFaviconThumbnail: some View {
        typeTile(Image(systemName: "link").font(.system(size: compact ? 17 : 16)))
    }

    private var videoThumbnail: some View {
        ZStack {
            if let thumb = videoThumb {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: thumbSize, height: thumbSize)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                Image(systemName: "play.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.white)
                    .shadow(radius: 2)
            } else {
                fileIconThumb(thumbnailIcon)
            }
        }
        .task(id: item.content) {
            let path = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
            // Check cache first
            if let cached = ImageCache.shared.videoThumbnail(forPath: path) {
                videoThumb = cached
                return
            }
            let url = URL(fileURLWithPath: path)
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 72, height: 72)
            if let cgImage = try? await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image {
                let img = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                ImageCache.shared.setVideoThumbnail(img, forPath: path)
                videoThumb = img
            }
        }
    }

    // MARK: - Helpers

    @AppStorage("showLinkURL") private var showLinkURL = false

    private var displayTitle: String {
        // Holding Option reveals every sensitive row's content in the list, not just the
        // selected one. (Each row reads `isOptionPressed` here, so all re-render on toggle.)
        if item.isSensitive, !OptionKeyMonitor.shared.isOptionPressed { return partialMask(item.content) }
        if item.contentType == .link, !showLinkURL, let linkTitle = item.linkTitle {
            return linkTitle
        }
        if let title = item.displayTitle { return title }
        // Fallback for legacy items without a precomputed displayTitle — never
        // render megabytes of raw content: a truncated first-line preview is
        // enough for a list row and avoids freezing SwiftUI on huge pastes.
        let cap = 500
        let head = item.content.prefix(cap)
        let firstLine = head.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? String(head)
        return firstLine
    }

    private func partialMask(_ text: String) -> String {
        SensitiveTextMask.partial(text)
    }

    private var sensitiveThumbnail: some View {
        ZStack(alignment: .bottomTrailing) {
            typeTile(Image(systemName: "lock.shield.fill")
                .font(.system(size: compact ? 13 : 16)))
            if let icon = appIcon(forBundleID: item.sourceAppBundleID, name: item.sourceApp) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 14, height: 14)
                    .grayscale(1)
                    .offset(x: 3, y: 3)
            }
        }
    }

    private var ocrBadge: some View {
        Text("OCR")
            .font(.system(size: 9, weight: .semibold, design: .rounded))
            .foregroundStyle(.orange)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.orange.opacity(0.12), in: Capsule())
    }

    private var thumbnailIcon: FileIconInfo {
        if item.contentType.isFileBased, item.contentType != .image {
            let firstPath = item.content.components(separatedBy: "\n").first ?? ""
            return isMultiFile
                ? FileIconInfo(symbol: "square.stack.3d.up.fill", color: .secondary)
                : fileIconInfo(firstPath)
        }
        if item.contentType == .image, item.content != "[Image]" {
            let firstPath = item.content.components(separatedBy: "\n").first ?? ""
            return isMultiFile
                ? FileIconInfo(symbol: "square.stack.3d.up.fill", color: .secondary)
                : fileIconInfo(firstPath)
        }
        if item.contentType == .mixed {
            return FileIconInfo(symbol: "square.stack.3d.up.fill", color: .secondary)
        }
        return FileIconInfo(symbol: item.contentType.icon, color: .secondary)
    }

    private func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    private var isMultiFile: Bool {
        item.contentType.isFileBased
            && item.content.contains("\n")
            && item.content != "[Image]"
    }

    /// 多文件条目的数量角标（文件图标缩略图与多图缩略图共用同一款）
    private var multiFileCountBadge: some View {
        let count = item.content.components(separatedBy: "\n").filter { !$0.isEmpty }.count
        return Text("\(count)")
            .font(.system(size: 9, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 3)
            .padding(.vertical, 1)
            .background(Self.badgeBackground, in: Capsule())
    }

}

/// 敏感条目的打码：只露出首行的头尾一两个字。列表行和贴边条卡片共用。
enum SensitiveTextMask {
    static func partial(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let firstLine = trimmed.components(separatedBy: .newlines).first ?? trimmed
        let count = firstLine.count
        switch count {
        case 0...4:
            return String(repeating: "•", count: max(count, 1))
        case 5...6:
            return String(firstLine.prefix(1)) + String(repeating: "•", count: count - 2) + String(firstLine.suffix(1))
        default:
            return String(firstLine.prefix(2)) + "••••" + String(firstLine.suffix(2))
        }
    }
}
