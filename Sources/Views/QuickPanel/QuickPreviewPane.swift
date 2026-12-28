import SwiftUI
import AVFoundation
import AppKit

struct QuickPreviewPane: View {
    @Environment(\.studioAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    let item: ClipItem
    var reveal = PreviewReveal()
    var searchText: String = ""
    var expand: (() -> Void)?
    enum Presentation { case inline, zoom, mainContent }
    var presentation: Presentation = .inline
    private var enlarged: Bool { presentation == .zoom }
    // 密码可能恰好是网址或路径。主动查看只显示原文，不解析为网页、文件或富文本。
    var sensitiveTextZoom: Bool { enlarged && item.isSensitive && item.isEditableText }
    private var mainContent: Bool { presentation == .mainContent }
    var onOpenInFinder: () -> Void = { QuickPanelWindowController.shared.dismiss() }
    @AppStorage(OCRTaskCoordinator.enableOCRKey) private var ocrEnabled = true
    @AppStorage("richTextPreviewEnabled") private var richTextPreviewEnabled = true
    @AppStorage(QuickPanelSettings.previewFontSizeKey) private var previewFontSizeStored = QuickPanelPreviewFontSize.defaultPoints
    @State private var allowHeavyPreview = false
    @State private var webPreviewReady = false
    @State private var cachedCodeSummary: CodePreviewSummary?
    @State private var dataURIImageData: Data?
    @State private var ocrCardWidth: CGFloat = 0

    private var previewFontSize: CGFloat {
        let configured = QuickPanelPreviewFontSize.resolvedPoints(previewFontSizeStored)
        return enlarged ? max(16, configured) : configured
    }

    /// OCR 卡片略小于正文，避免抢图面；下限 10pt 保证可读。
    private var ocrFontSize: CGFloat {
        max(previewFontSize - 1, 10)
    }

    struct CodePreviewSummary: Equatable {
        let language: CodeLanguage
        let lineCount: Int
        let characterCount: Int
        let snippet: String
        let isTruncated: Bool
        let supportsExpandedPreview: Bool
    }

    private var isContentImage: Bool {
        item.contentType == .image && !item.isMultiFileImage
            && (item.content == "[Image]" || item.imageData != nil || item.sourceImageFileURL != nil)
    }

    private var heavyPreviewDelay: Duration {
        switch item.contentType {
        case .code, .link:
            return .milliseconds(260)
        default:
            return .milliseconds(120)
        }
    }

    private var codeSummary: CodePreviewSummary {
        // For huge payloads, buildCodeSummary splits the whole string by
        // newlines — a 10 MB paste can block the main thread for hundreds
        // of ms per render. We lazily cache the result and compute it off
        // the main actor in `.task(id:)`; a lightweight fallback is used
        // only on the very first render.
        if let cached = cachedCodeSummary {
            return cached
        }
        return Self.cheapCodeSummary(text: item.content, language: item.resolvedCodeLanguage)
    }

    /// O(preview limit) summary used as an instant placeholder while the
    /// detached task computes the real summary. It never scans the full
    /// content, so even multi-megabyte items stay responsive.
    static func cheapCodeSummary(
        text: String,
        language: CodeLanguage?,
        previewLineLimit: Int = 8,
        previewCharacterLimit: Int = 420
    ) -> CodePreviewSummary {
        let resolvedLanguage = language ?? .unknown
        let head = String(text.prefix(previewCharacterLimit * 2))
        let lines = head.components(separatedBy: .newlines)
        let previewLines = Array(lines.prefix(previewLineLimit)).joined(separator: "\n")
        var snippet = String(previewLines.prefix(previewCharacterLimit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let textCount = text.count
        let approxTruncated = text.count > head.count || lines.count > previewLineLimit
        if approxTruncated, !snippet.isEmpty, !snippet.hasSuffix("…") {
            snippet += "…"
        }
        return CodePreviewSummary(
            language: resolvedLanguage,
            lineCount: max(lines.count, 1),
            characterCount: textCount,
            snippet: snippet,
            isTruncated: approxTruncated,
            supportsExpandedPreview: false
        )
    }

    @ViewBuilder private var details: some View {
        if sensitiveTextZoom {
            textPreview
        } else if presentation != .inline {
            // 放大只改变容器。短信、链接、代码、OCR 等沿用右栏的内容和交互。
            quickContentArea
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 14))
        } else {
            inlineDetails
        }
    }

    private var inlineDetails: some View {
        VStack(spacing: 0) {
            quickContentArea
                .background(.primary.opacity(isContentImage || item.isSingleFileBackedImage ? 0 : 0.048))
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            // 放大入口和信息按钮同排，避免遮住验证码、滚动文字和播放器控件。
            if !isContentImage {
                HStack(spacing: 4) {
                    if !item.isSensitive {
                        StudioPreviewCaption(item: item, compact: true)
                    } else {
                        Spacer()
                    }
                    if let expand {
                        Button(action: expand) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 13)).frame(width: 28, height: 28)
                                .background(.primary.opacity(0.07), in: Circle())
                        }
                        .buttonStyle(StudioPress())
                        .accessibilityLabel(L10n.tr("quick.expandPreview"))
                        .help(L10n.tr("quick.expandPreview"))
                    }
                }
                .padding(.horizontal, 4).padding(.top, 10)
            }
            propertiesSection
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
                .padding(.top, 10)
        }
    }

    @ViewBuilder
    var body: some View {
        if !item.isGone {
        Group {
            // 主窗口的遮罩还要保护 OCR 和属性区，统一由 ClipDetailView 包裹。
            if !mainContent && item.isSensitive {
                SensitiveMask(itemID: item.itemID, reveal: reveal, compactMask: enlarged) { details }.id(item.persistentModelID)
            } else {
                details
            }
        }
        .frame(maxWidth: .infinity, maxHeight: enlarged ? nil : .infinity, alignment: enlarged ? .center : .top)
        .task(id: item.persistentModelID) {
            guard !Task.isCancelled, !item.isGone, !sensitiveTextZoom else { return }
            let delay = heavyPreviewDelay
            allowHeavyPreview = false
            webPreviewReady = false
            cachedCodeSummary = nil
            dataURIImageData = nil
            if !mainContent { retryLinkMetadataIfNeeded() }

            if item.contentType == .code {
                let content = item.content
                let lang = item.resolvedCodeLanguage
                let summary = await Task.detached(priority: .userInitiated) {
                    QuickPreviewPane.buildCodeSummary(text: content, language: lang)
                }.value
                if !Task.isCancelled {
                    cachedCodeSummary = summary
                }
            }

            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, !item.isGone else { return }
            allowHeavyPreview = true

            if item.contentType == .link,
               shouldRenderBase64DataImagePreview,
               item.imageData == nil {
                // Legacy fallback: pre-existing clips without `imageData` need the
                // URI string decoded once. New clips already have bytes in
                // `imageData` from capture-time pre-decode, so we skip this path.
                let content = item.content
                let decoded = await Task.detached(priority: .userInitiated) {
                    DataImageURI.decodedImageData(from: content)
                }.value
                guard !Task.isCancelled else { return }
                dataURIImageData = decoded
            }
        }
        } // zombie-object guard: isDeleted alone is unsafe after deleteAndNotify — see QuickPanelView.swift
    }

    /// 右栏、贴边预览和空格浮层共用这一个分派点。新增类型必须明确预览方式。
    @ViewBuilder
    private var quickContentArea: some View {
        switch item.contentType {
        case .text:
            if let message = item.smsMessageText {
                SMSCodePreview(code: item.content, message: message, messageFontSize: previewFontSize,
                               fitsContent: enlarged)
            } else if let path = item.revealableFinderPath {
                singleFile(path)
            } else {
                textPreview
            }
        case .code:
            codePreview
        case .link:
            linkPreview
        case .phone:
            phonePreview
                .fixedSize(horizontal: false, vertical: enlarged)
                .padding(.bottom, enlarged ? 24 : 0)
        case .color:
            colorPreview.padding(14)
                .fixedSize(horizontal: false, vertical: enlarged)
                .padding(.bottom, enlarged ? 24 : 0)
        case .image where isContentImage:
            imagePreviewWithOCR
        case .video where !item.content.contains("\n"):
            videoPreview
                .frame(maxHeight: mainContent ? 400 : .infinity)
                .padding(mainContent ? 16 : 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .audio where !item.content.contains("\n"):
            audioPreview.padding(mainContent ? 16 : 14)
                .fixedSize(horizontal: false, vertical: enlarged)
                .padding(.bottom, enlarged ? 24 : 0)
        case .file, .document, .archive, .application, .image, .audio, .video:
            filePreview
        case .mixed where item.content.isEmpty || item.content == "[Image]" || item.content == "[Mixed]":
            if !item.resolvedFilePaths.isEmpty {
                filePreview
            } else if let data = item.imageData {
                ZoomablePreviewImageView(source: .inMemory(data: data, cacheKey: item.itemID),
                                         maxPixelSize: enlarged ? 1860 : 900, cornerRadius: 13)
            } else {
                textPreview
            }
        case .mixed, .email:
            textPreview
        }
    }

    @ViewBuilder private var textPreview: some View {
        if enlarged, (sensitiveTextZoom || !item.hasRichText), searchText.isEmpty,
           item.content.utf8.count <= NativeTextView.renderabilityScanLimit {
            ViewThatFits(in: .vertical) {
                Text(verbatim: item.content)
                    .font(.system(size: previewFontSize))
                    .lineSpacing(previewFontSize * 0.6)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                    .fixedSize(horizontal: false, vertical: true)
                zoomedNativeText
            }
        } else if enlarged {
            zoomedNativeText
        } else {
            nativeText.padding(14)
        }
    }

    private var zoomedNativeText: some View {
        nativeText.padding(.horizontal, 10).padding(.vertical, 12)
    }

    private var nativeText: some View {
        NativeTextView(
            text: item.content,
            richTextData: item.richTextData,
            richTextType: item.richTextType,
            allowRichRender: !sensitiveTextZoom && richTextPreviewEnabled && allowHeavyPreview,
            itemID: item.itemID,
            searchText: item.contentType == .text ? searchText : "",
            fontSize: previewFontSize,
            hidesScrollerTrack: true,
            zoomedText: enlarged
        )
        .id(item.persistentModelID)
        .frame(maxWidth: .infinity, maxHeight: enlarged ? nil : .infinity)
    }

    @State private var colorDisplayFormat: ColorFormat?

    @ViewBuilder
    private var colorPreview: some View {
        if let parsed = ColorConverter.parse(item.content) {
            let displayFmt = colorDisplayFormat ?? parsed.originalFormat
            VStack(spacing: 12) {
                Circle()
                    .fill(Color(nsColor: parsed.nsColor))
                    .frame(width: 64, height: 64)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                    .shadow(color: Color(nsColor: parsed.nsColor).opacity(0.4), radius: 8, y: 3)

                Text(parsed.formatted(displayFmt))
                    .font(.system(size: previewFontSize, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                HStack(spacing: 6) {
                    ForEach(ColorFormat.allCases, id: \.self) { fmt in
                        Button {
                            colorDisplayFormat = fmt
                            item.content = parsed.formatted(fmt)
                            item.displayTitle = item.content
                        } label: {
                            Text(fmt.rawValue)
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    displayFmt == fmt
                                        ? accent.color.opacity(0.15)
                                        : Color.primary.opacity(0.05),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            .onChange(of: item.id) { colorDisplayFormat = nil }
        } else {
            // Fallback: show raw color text if parsing fails
            Text(item.content)
                .font(.system(size: previewFontSize, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
        }
    }

    @ViewBuilder
    private var imagePreview: some View {
        ZoomableClipImagePreview(
            item: item, reveal: reveal,
            maxPixelSize: enlarged ? 1860 : 900,
            thumbnailSize: 180,
            cornerRadius: 13,
            onDoubleClick: {
                QuickLookHelper.shared.openInPreviewApp(item: item, reveal: reveal)
            },
            onExpand: enlarged || item.isSensitive ? nil : expand ?? {
                QuickLookHelper.shared.toggle(item: item, reveal: reveal)
            }
        )
        .pointerCursor()
    }

    private var imagePreviewWithOCR: some View {
        VStack(spacing: 10) {
            ClipImageStage(item: item) { imagePreview }
            if !item.isSensitive && !item.isMultiFileImage {
                StudioPreviewCaption(item: item, compact: true)
            }

            if ocrEnabled, let ocrText = item.ocrText, !ocrText.isEmpty {
                ocrSnippetCard(text: ocrText)
            }
        }
        .padding(.top, 6)
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func ocrSnippetCard(text: String) -> some View {
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("OCR")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent.ink(dark: scheme == .dark))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent.color.opacity(0.12), in: Capsule())
                Text(L10n.tr("quick.ocrMatch"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("detail.ocr.copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            // TextKit on purpose (not SwiftUI Text/ScrollView): OCR text runs
            // thousands of characters, and SwiftUI re-measures the whole string
            // on every layout pass of the pane — NativeTextView lays out lazily
            // and keeps that cost out of the SwiftUI layout graph entirely.
            // Height: sized to the text (measured once per text+width, cached)
            // so short results don't leave a mostly-blank card; capped at the
            // card's original 120pt with internal scrolling beyond that, so it
            // never crowds out the image preview above.
            NativeTextView(
                text: text,
                allowRichRender: false,
                itemID: item.itemID,
                searchText: searchText,
                fontSize: ocrFontSize,
                textColor: .secondaryLabelColor,
                hidesScrollerTrack: true
            )
            .id(item.persistentModelID)
            .frame(height: ocrCardWidth > 0
                ? min(max(NativeTextView.measuredHeight(text: text, width: ocrCardWidth, fontSize: ocrFontSize), 36), 120)
                : 56)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { width in
                ocrCardWidth = width
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(0.05))
        )
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var videoPreview: some View {
        VideoThumbnailView(
            path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
            storedThumbnail: item.imageData
        )
            .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private var audioPreview: some View {
        AudioPlayerView(
            path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
            iconSize: mainContent ? 64 : 48,
            nameFont: .system(size: mainContent ? 15 : 13, weight: .medium),
            onOpenInFinder: onOpenInFinder
        )
    }


    private func singleFile(_ path: String) -> some View {
        SingleFilePreview(
            path: path, iconSize: mainContent ? 64 : 48,
            nameFont: .system(size: mainContent ? 15 : 13, weight: .medium),
            shortcutHint: item.revealableFinderPath == nil ? nil : "⌘O",
            onOpenInFinder: onOpenInFinder
        )
        .padding(14)
        .fixedSize(horizontal: false, vertical: enlarged)
        .padding(.bottom, enlarged ? 24 : 0)
    }

    @ViewBuilder
    private var filePreview: some View {
        let paths = item.contentType == .mixed ? item.resolvedFilePaths
            : item.content.components(separatedBy: "\n").filter { !$0.isEmpty }
        if paths.count == 1, let path = paths.first {
            singleFile(path)
        } else {
            // 多图即使带首张缩略图，也必须列出全部路径。只查询可见文件的图标。
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                        FileRow(path: path, listThumbnail: index == 0 ? item.listThumbnailOfFirstFile : nil,
                                onOpenInFinder: onOpenInFinder)
                    }
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    @AppStorage("webPreviewEnabled") private var webPreviewEnabled = true
    @AppStorage("imageLinkPreviewEnabled") private var imageLinkPreviewEnabled = true
    @AppStorage("showLinkURL") private var showLinkURL = false
    @AppStorage("offlineModeEnabled") private var offlineModeEnabled = false

    @ViewBuilder
    private var linkPreview: some View {
        if shouldRenderBase64DataImagePreview {
            dataURIImagePreview
        } else if let url = item.resolvedURL {
            let webviewActive = ((imageLinkPreviewEnabled && LinkMetadataFetcher.isImageURL(item.content)) || webPreviewEnabled) && allowHeavyPreview && !offlineModeEnabled
            if webviewActive {
                ZStack {
                    // WebView 始终驻留，加载完成前透明
                    VStack(alignment: .leading, spacing: 0) {
                        linkSummaryHeader(url: url)
                            .padding(.horizontal, 18)
                            .padding(.top, 12)
                            .padding(.bottom, 10)

                        Divider().opacity(0.25)

                        WebPreviewView(url: url, isZoom: enlarged) { ready in
                            webPreviewReady = ready
                        }
                        .id(url)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                    }
                    .opacity(webPreviewReady ? 1 : 0)

                    // 加载态只显示居中大卡，不显示上方 header/按钮
                    if !webPreviewReady {
                        linkStaticPreview(url: url)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 10)
                    }
                }
            } else {
                linkStaticPreview(url: url)
                    .padding(.horizontal, 10)
                    .padding(.top, 10)
                    .padding(.bottom, enlarged ? 44 : 10)
            }
        } else {
            NativeTextView(
                text: item.content,
                richTextData: item.richTextData,
                richTextType: item.richTextType,
                allowRichRender: richTextPreviewEnabled && allowHeavyPreview,
                itemID: item.itemID,
                fontSize: previewFontSize,
                hidesScrollerTrack: true
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(14)
        }
    }

    private var shouldRenderBase64DataImagePreview: Bool {
        guard imageLinkPreviewEnabled || webPreviewEnabled else { return false }
        // `imageData` set on a `.link` clip means capture-time pre-decode of a
        // base64 data URI — fast path, no need to materialize the URI string here.
        if item.imageData != nil { return true }
        return DataImageURI.isBase64DataImageURI(item.content)
    }

    private var dataURIImagePreview: some View {
        ZoomableClipImagePreview(
            item: item, reveal: reveal,
            supplementalData: dataURIImageData,
            maxPixelSize: 900,
            thumbnailSize: 180,
            cornerRadius: 13,
            onDoubleClick: {
                QuickLookHelper.shared.openInPreviewApp(item: item, reveal: reveal)
            }
        )
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .pointerCursor()
    }

    // MARK: - Link Static Preview

    @State private var isLinkButtonHovered = false

    @ViewBuilder
    private var codePreview: some View {
        let summary = codeSummary

        if enlarged, allowHeavyPreview, !summary.supportsExpandedPreview {
            // 超长代码仍可滚动到全文，不强制走语法高亮。
            nativeText.padding(14)
        } else if allowHeavyPreview, summary.supportsExpandedPreview {
            CodePreviewView(
                code: item.content,
                language: item.resolvedCodeLanguage,
                deferredHighlightDelayMs: 120,
                maximumHighlightedCharacters: 12_000,
                fontSize: previewFontSize,
                hidesScrollerTrack: true
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                Text(summary.snippet)
                    .font(.system(size: previewFontSize, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func linkSummaryHeader(url: URL) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                if let img = validFavicon(minSize: 24) {
                    Image(nsImage: img)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 28, height: 28)
                } else {
                    Image(systemName: "globe")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        quickMetadataBadge(Self.displayHost(for: url))
                        if let scheme = url.scheme?.uppercased(), !scheme.isEmpty {
                            quickMetadataBadge(scheme)
                        }

                        Spacer(minLength: 8)

                        Button {
                            NSWorkspace.shared.open(url)
                        } label: {
                            HStack(spacing: 4) {
                                Image(nsImage: defaultBrowserIcon)
                                    .resizable()
                                    .aspectRatio(contentMode: .fit)
                                    .frame(width: 14, height: 14)
                                Text(L10n.tr("detail.openInBrowser"))
                                    .font(.system(size: 12))
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if let title = item.linkTitle, !title.isEmpty, title != url.absoluteString {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Text(url.absoluteString)
                        .font(.system(size: 11))
                        .foregroundStyle(accent.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func quickMetadataBadge(_ text: String) -> some View {
        // Bump lowercase text slightly so its x-height roughly matches
        // cap-height of uppercase siblings (e.g. "HTTPS" badge).
        let hasLowercase = text.contains(where: { $0.isLowercase })
        return Text(text)
            .font(.system(size: hasLowercase ? 12 : 10, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.06), in: Capsule())
    }

    @ViewBuilder
    private func linkStaticPreview(url: URL) -> some View {
        VStack(spacing: 10) {
            if let img = validFavicon(minSize: 32) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(.secondary)
                    .frame(width: 48, height: 48)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
            }

            if let title = item.linkTitle, !title.isEmpty, title != url.absoluteString {
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }

            HStack(spacing: 6) {
                quickMetadataBadge(Self.displayHost(for: url))
                if let scheme = url.scheme?.uppercased(), !scheme.isEmpty {
                    quickMetadataBadge(scheme)
                }
            }

            Text(url.absoluteString)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(accent.color)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)

            let path = Self.displayPath(for: url)
            if !path.isEmpty {
                Text(path)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Button {
                NSWorkspace.shared.open(url)
            } label: {
                HStack(spacing: 6) {
                    Image(nsImage: defaultBrowserIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                    Text(L10n.tr("detail.openInBrowser"))
                        .font(.system(size: 12))
                    // ⌘O opens the link in the browser — mirror the file preview hint.
                    Text("⌘O")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                        .padding(.leading, 2)
                }
                .foregroundStyle(isLinkButtonHovered ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .onHover { isLinkButtonHovered = $0 }
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: enlarged ? nil : .infinity, alignment: .center)
    }

    private func retryLinkMetadataIfNeeded() {
        guard item.contentType == .link,
              !DataImageURI.isDataImageURI(item.content),
              item.linkTitle == nil,
              let context = item.modelContext,
              let _ = URL(string: item.content.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return }
        // Mirror the gate in `ClipboardManager.refreshLinkMetadataIfNeeded` —
        // offline mode (master), web preview, or raw URL preference must all
        // keep the retry path quiet (issue #46).
        if UserDefaults.standard.bool(forKey: "offlineModeEnabled") { return }
        guard webPreviewEnabled, !showLinkURL else { return }
        let targetItem = item
        let urlString = item.content
        Task {
            let metadata = await LinkMetadataFetcher.shared.fetchMetadata(urlString: urlString)
            await MainActor.run {
                guard !targetItem.isGone, targetItem.content == urlString else { return }
                if let title = metadata.title, !title.isEmpty { targetItem.linkTitle = title }
                if let favicon = metadata.faviconData, targetItem.faviconData == nil { targetItem.faviconData = favicon }
                ClipItemStore.saveAndNotifyContent(context)
            }
        }
    }

    private func validFavicon(minSize: CGFloat) -> NSImage? {
        guard let data = item.faviconData, let img = NSImage(data: data) else { return nil }
        let size = img.representations.first.map { CGFloat(max($0.pixelsWide, $0.pixelsHigh)) } ?? max(img.size.width, img.size.height)
        return size >= minSize ? img : nil
    }

    private var defaultBrowserIcon: NSImage {
        guard let browserURL = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://")!) else {
            return NSWorkspace.shared.icon(for: .html)
        }
        return NSWorkspace.shared.icon(forFile: browserURL.path)
    }

    nonisolated static func buildCodeSummary(
        text: String,
        language: CodeLanguage?,
        previewLineLimit: Int = 8,
        previewCharacterLimit: Int = 420,
        expandedPreviewCharacterLimit: Int = 20_000
    ) -> CodePreviewSummary {
        let resolvedLanguage = language ?? .unknown
        let lines = text.components(separatedBy: .newlines)
        let lineCount = max(lines.count, 1)
        let previewLines = Array(lines.prefix(previewLineLimit)).joined(separator: "\n")
        var snippet = String(previewLines.prefix(previewCharacterLimit)).trimmingCharacters(in: .whitespacesAndNewlines)
        let isTruncated = lineCount > previewLineLimit || previewLines.count > previewCharacterLimit

        if snippet.isEmpty {
            snippet = String(text.prefix(min(previewCharacterLimit, text.count))).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if isTruncated, !snippet.isEmpty, !snippet.hasSuffix("…") {
            snippet += "…"
        }

        return CodePreviewSummary(
            language: resolvedLanguage,
            lineCount: lineCount,
            characterCount: text.count,
            snippet: snippet,
            isTruncated: isTruncated,
            supportsExpandedPreview: text.count <= expandedPreviewCharacterLimit
        )
    }

    static func displayHost(for url: URL) -> String {
        let host = url.host(percentEncoded: false) ?? url.host ?? url.absoluteString
        return host.replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
    }

    static func displayPath(for url: URL) -> String {
        var parts: [String] = []
        let path = url.path
        if !path.isEmpty, path != "/" {
            parts.append(path)
        }
        if let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.query, !query.isEmpty {
            parts.append("?\(query)")
        }
        return parts.joined()
    }

    // MARK: - Phone Preview

    private var phonePreview: some View {
        let number = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 20) {
            Image(systemName: "phone.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.mint)

            Text(number)
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .textSelection(.enabled)

            HStack(spacing: 16) {
                phoneActionButton(
                    icon: "phone.fill",
                    label: L10n.tr("phone.call"),
                    color: .green
                ) {
                    if let url = URL(string: "tel:\(number)") {
                        NSWorkspace.shared.open(url)
                    }
                }

                phoneActionButton(
                    icon: "message.fill",
                    label: L10n.tr("phone.message"),
                    color: .blue
                ) {
                    if let url = URL(string: "sms:\(number)") {
                        NSWorkspace.shared.open(url)
                    }
                }

                phoneActionButton(
                    icon: "doc.on.doc.fill",
                    label: L10n.tr("phone.copy"),
                    color: .orange
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(number, forType: .string)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func phoneActionButton(icon: String, label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundStyle(color)
                    .frame(width: 40, height: 40)
                    .background(color.opacity(0.1), in: Circle())
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // MARK: - Properties

    private var propertiesSection: some View {
        ClipPropertiesView(item: item, fontSize: 12.5, compactSummary: !item.isSensitive) { path in
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
            onOpenInFinder()
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 7)
    }
}

/// 视图始终按最终尺寸布局。仅对承载卡片的图层做入场动画，
/// 避免缩放时 AppKit 给原生滚动区和文档分别取整。
struct PanelZoomEntrance<Content: View>: NSViewControllerRepresentable {
    let enabled: Bool
    @ViewBuilder let content: () -> Content

    final class Host: NSHostingController<AnyView> {
        var animated = false
        private var entered = false

        override func viewDidLayout() {
            super.viewDidLayout()
            guard !entered, view.window != nil, !view.bounds.isEmpty, let layer = view.layer else { return }
            entered = true
            guard animated else { return }

            let zoom = CAKeyframeAnimation(keyPath: "transform")
            zoom.values = [0.92, 1.01, 1.0].map { (scale: CGFloat) in
                var pose = CATransform3DMakeScale(scale, scale, 1)
                pose.m41 = (1 - scale) * layer.bounds.width * (0.5 - layer.anchorPoint.x)
                pose.m42 = (1 - scale) * layer.bounds.height * (0.5 - layer.anchorPoint.y)
                return NSValue(caTransform3D: pose)
            }
            zoom.keyTimes = [0, 0.75, 1]
            zoom.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.22, 0.76, 0.2, 1),
                                    CAMediaTimingFunction(name: .easeOut)]
            zoom.duration = 0.24
            layer.add(zoom, forKey: "previewZoom")

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.12
            layer.add(fade, forKey: "previewFade")
        }
    }

    func makeNSViewController(context: Context) -> Host {
        let host = Host(rootView: AnyView(content().environment(\.self, context.environment)))
        host.animated = enabled
        host.view.wantsLayer = true
        return host
    }

    func updateNSViewController(_ host: Host, context: Context) {
        host.rootView = AnyView(content().environment(\.self, context.environment))
    }
}

/// 两个窗口共用放大层的按键分派。复制、选择文本等交给当前内容视图。
enum ClipZoomKey {
    case open, close, actions, consume, passthrough

    init(_ event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        switch event.keyCode {
        case 53:
            self = event.isARepeat ? .consume : .close
        case 49 where !command && !event.modifierFlags.contains(.control):
            self = event.isARepeat ? .consume : .close
        case 31 where command:
            self = event.isARepeat ? .consume : .open
        case 40 where command:
            self = event.isARepeat ? .consume : .actions
        case 36, 76:
            self = command ? .passthrough : .consume
        default:
            self = .passthrough
        }
    }
}

struct ClipZoomOverlay: View {
    let item: ClipItem
    let previewReveal: PreviewReveal
    let searchText: String
    let closeZoom: () -> Void
    var onOpenInFinder: () -> Void = { QuickPanelWindowController.shared.dismiss() }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage(QuickPanelSettings.previewFontSizeKey) private var previewFontSizeStored = QuickPanelPreviewFontSize.defaultPoints

    private var textCard: Bool {
        if item.isSensitive { return item.isEditableText }
        return item.contentType == .text && item.smsMessageText == nil && item.revealableFinderPath == nil
    }

    private func cardWidth(textCard: Bool) -> CGFloat {
        if item.contentType == .image { return 930 }
        guard textCard, (item.isSensitive || !item.hasRichText),
              item.content.utf8.count <= NativeTextView.renderabilityScanLimit else { return 624 }
        let points = max(16, QuickPanelPreviewFontSize.resolvedPoints(previewFontSizeStored))
        let width = (item.content as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: points)]).width
        // 两侧内边距、关闭按钮和原生文本容器的行内留白。
        return min(624, max(240, ceil(width) + 2 * (12 + 20) + 40 + 10))
    }

    var card: some View {
        let textCard = self.textCard
        return QuickPreviewPane(item: item, reveal: previewReveal, searchText: searchText, presentation: .zoom,
                         onOpenInFinder: onOpenInFinder)
            .padding(.trailing, textCard ? 40 : 0)
            .padding(.top, textCard ? 0 : 34)
            .padding(12)
            .frame(maxWidth: cardWidth(textCard: textCard))
            .foregroundStyle(colorScheme == .dark ? Color.pm(0xf5f4f5) : Color.pm(0x24232a))
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(colorScheme == .dark ? Color.pm(0x2e2d32) : Color.pm(0xf2f1f2))
                    .shadow(color: .black.opacity(colorScheme == .dark ? 0.46 : 0.24), radius: 35, y: 15)
            }
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(.white.opacity(0.24)).allowsHitTesting(false))
            .overlay(alignment: .topTrailing) {
                Button(action: closeZoom) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14))
                        .frame(width: 34, height: 34)
                        .contentShape(Circle())
                }
                .accessibilityLabel(L10n.tr("quick.close"))
                .buttonStyle(StudioPress()).padding(12)
            }
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.4)
                .contentShape(Rectangle())
                .onTapGesture { closeZoom() }
            PanelZoomEntrance(enabled: !reduceMotion) {
                card
                    .padding(.horizontal, 20)
                    .padding(.vertical, textCard ? 12 : 24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.clear.contentShape(Rectangle()).onTapGesture { closeZoom() })
            }
        }
    }
}
