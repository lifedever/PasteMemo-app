import SwiftUI
import SwiftData
import AppKit
import AVFoundation

struct MainWindowControls: View {
    @ObservedObject var clipboardManager: ClipboardManager

    var body: some View {
        HStack(spacing: 1) {
            StudioIcon(symbol: clipboardManager.isPaused ? "play" : "pause",
                       title: L10n.tr(clipboardManager.isPaused ? "menu.resume" : "menu.pause"),
                       active: clipboardManager.isPaused) { clipboardManager.togglePause() }
                .disabled(RelayManager.shared.isActive)
            StudioIcon(symbol: "arrow.right.arrow.left",
                       title: L10n.tr(RelayManager.shared.isActive ? "relay.exitRelay" : "relay.startRelay"),
                       active: RelayManager.shared.isActive) {
                if RelayManager.shared.isActive { RelayManager.shared.deactivate() }
                else { RelayManager.shared.activate() }
            }
        }
        .modifier(GlassSurface(shape: Capsule()))
    }
}

struct ClipDetailView: View {
    let item: ClipItem
    var reveal = PreviewReveal()
    let clipboardManager: ClipboardManager
    @Binding var showCommandPalette: Bool
    let onPinChange: () -> Void
    @Environment(\.modelContext) private var modelContext
    @Environment(\.studioAccent) private var accent
    @Environment(\.colorScheme) private var scheme

    @State private var isEditing = false
    @State private var editingContent = ""
    @State private var decodedLinkImageData: Data?
    @State private var ocrCardWidth: CGFloat = 0
    @State private var showsRecognition = false
    @AppStorage(OCRTaskCoordinator.enableOCRKey) private var ocrEnabled = true

    private var isEditableType: Bool { item.isEditableText }

    @ViewBuilder
    var body: some View {
        if item.isGone { EmptyView() } else {
        VStack(alignment: .leading, spacing: 0) {
            detailHeader
            if item.isSensitive {
                if isEditing {
                    contentArea
                } else {
                    SensitiveMask(itemID: item.itemID, reveal: reveal) { details }
                        .id(item.persistentModelID)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                details
            }
        }
        .background(Color.pm(scheme == .dark ? 0x232325 : 0xfcfcfd))
        .onChange(of: item.persistentModelID) {
            showsRecognition = false
            if isEditing { cancelEdit() }
        }
        } // isDeleted guard
    }

    // Keep the properties and OCR in the same reveal scope as the preview.
    private var details: some View {
        VStack(alignment: .leading, spacing: 0) {
            contentArea
                .clipShape(RoundedRectangle(cornerRadius: 17, style: .continuous))
            if item.contentType == .image, ocrEnabled, !useRecognitionButton {
                ocrCard
                Spacer().frame(height: 8)
            }
            propertiesCard
            if item.contentType == .image { Spacer(minLength: 0) }
        }
    }

    // MARK: - Content Area

    @ViewBuilder
    private var contentArea: some View {
        if isEditing {
            editableTextPreview
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if item.contentType == .link {
            VStack(alignment: .leading, spacing: 0) {
                contentPreview
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if item.contentType == .image, item.imageData != nil || item.isSingleFileBackedImage {
            VStack(alignment: .leading, spacing: 16) {
                contentPreview
                    .aspectRatio(520 / 285, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 13))
                    .modifier(StudioExpandImage(item: item))
                if !item.isSensitive && !item.isMultiFileImage {
                    HStack {
                        StudioImageCaption(item: item)
                        if useRecognitionButton {
                            Button { showsRecognition.toggle() } label: {
                                Image(systemName: "text.viewfinder")
                                    .foregroundStyle(.secondary)
                                    .frame(width: 30, height: 30)
                            }
                            .buttonStyle(StudioPress())
                            .accessibilityLabel(L10n.tr("detail.ocr"))
                            .help(ocrStatusText)
                            .popover(isPresented: $showsRecognition) {
                                ocrCard.frame(width: 354)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        } else if item.contentType == .video, !item.content.contains("\n") {
            VStack { contentPreview }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .audio, !item.content.contains("\n") {
            audioPreview
        } else if item.contentType == .code {
            CodePreviewView(code: item.content, language: item.resolvedCodeLanguage, insets: NSSize(width: 16, height: 16))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let smsText = item.smsMessageText, item.contentType == .text {
            // 短信验证码条目:大号显示码 + 短信原文,不走普通文本渲染
            SMSCodePreview(code: item.content, message: smsText)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if item.contentType == .text {
            contentPreview
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if item.contentType == .color {
            contentPreview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if item.contentType == .phone {
            phonePreview
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isSingleFile {
            SingleFilePreview(
                path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
                iconSize: 64,
                nameFont: .system(size: 15, weight: .medium)
            )
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { contentPreview }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 16)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
    }

    // MARK: - Detail toolbar

    private var detailHeader: some View {
        ViewThatFits(in: .horizontal) {
            headerRow { primaryActions() }
            if !isEditing && !item.content.isEmpty {
                headerRow { primaryActions(compactQueue: true) }
            }
            headerRow { primaryActions().labelStyle(.iconOnly) }
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    title
                    Spacer(minLength: 0)
                    MainWindowControls(clipboardManager: clipboardManager)
                    itemTools.modifier(GlassSurface(shape: Capsule()))
                }
                .frame(height: 61)
                HStack(spacing: 8) {
                    if !isEditing {
                        mutationTools.modifier(GlassSurface(shape: Capsule()))
                    }
                    Spacer(minLength: 0)
                    ViewThatFits(in: .horizontal) {
                        primaryActions().fixedSize()
                        primaryActions().labelStyle(.iconOnly)
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .padding(.horizontal, 22)
        .background(WindowDragArea())
    }

    private var title: some View {
        Text(item.contentType.label)
            .font(.system(size: 15, weight: .semibold)).lineLimit(1)
    }

    private func headerRow(@ViewBuilder trailing: () -> some View) -> some View {
        HStack(spacing: 8) {
            title
            Spacer(minLength: 0)
            MainWindowControls(clipboardManager: clipboardManager)
            HStack(spacing: 1) {
                if !isEditing { mutationTools }
                itemTools
            }
            .modifier(GlassSurface(shape: Capsule()))
            trailing().fixedSize()
        }
        .frame(height: 61)
    }

    private var itemTools: some View {
        HStack(spacing: 1) {
            StudioIcon(symbol: item.isPinned ? "pin.fill" : "pin",
                       title: L10n.tr(item.isPinned ? "action.unpin" : "action.pin"),
                       active: item.isPinned) {
                item.isPinned.toggle()
                ClipItemStore.saveAndNotify(modelContext)
                onPinChange()
            }
            StudioIcon(symbol: "eye", title: L10n.tr("quick.preview")) {
                QuickLookHelper.shared.toggle(item: item, reveal: reveal)
            }
            .disabled(!QuickLookHelper.shared.allowsPreview(item, reveal: reveal))
            StudioIcon(symbol: "ellipsis", title: L10n.tr("quick.actions"), active: showCommandPalette) {
                showCommandPalette.toggle()
            }
        }
    }

    private var mutationTools: some View {
        HStack(spacing: 1) {
            StudioIcon(symbol: "trash", title: L10n.tr("cmd.delete")) {
                NotificationCenter.default.post(name: Notification.Name("deleteSelectedFromDetail"), object: nil)
            }
            if isEditableType {
                StudioIcon(symbol: "pencil", title: L10n.tr("action.edit"), action: enterEditMode)
            }
            if item.isSensitive {
                StudioIcon(symbol: "lock.shield.fill", title: L10n.tr("sensitive.unmarkSensitive"),
                           active: true) {
                    item.isSensitive = false
                    ClipItemStore.saveAndNotify(modelContext)
                }
            }
        }
    }

    private func primaryActions(compactQueue: Bool = false) -> some View {
        HStack(spacing: 8) {
            if isEditing {
                editButtons
            } else {
                if !item.content.isEmpty {
                    if compactQueue { relayButton.labelStyle(.iconOnly) }
                    else { relayButton }
                }
                copyButton
            }
        }
    }

    private var copyButton: some View {
        Button {
            clipboardManager.writeToPasteboard(item)
            NotificationCenter.default.post(
                name: Notification.Name("copyItemFromDetail"),
                object: nil
            )
        } label: {
            Label(L10n.tr("action.copy"), systemImage: "doc.on.doc")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 13).frame(height: 33)
                .background(accent.color.gradient, in: Capsule())
        }
        .buttonStyle(StudioPress())
        .help(L10n.tr("action.copy"))
    }

    private var relayButton: some View {
        Button {
            RelayManager.shared.addToQueue(clipItems: [item])
        } label: {
            Label(L10n.tr("relay.addToQueue"), systemImage: "text.badge.plus")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(scheme == .dark ? Color.white : .pm(0x25252b))
                .padding(.horizontal, 12).frame(height: 33)
                .modifier(GlassSurface(shape: Capsule()))
        }
        .buttonStyle(StudioPress())
        .help(L10n.tr("relay.addToQueue"))
    }

    @ViewBuilder
    private var editButtons: some View {
        Button { cancelEdit() } label: {
            Label(L10n.tr("action.cancel"), systemImage: "arrow.uturn.backward")
        }
        .modifier(StudioAction())
        .help(L10n.tr("action.cancel"))

        Button { saveEdit() } label: {
            Label(L10n.tr("action.save"), systemImage: "square.and.arrow.down")
        }
        .modifier(StudioAction(prominent: true))
        .disabled(editingContent.isEmpty)
        .help(L10n.tr("action.save"))
    }

    private func enterEditMode() {
        editingContent = item.content
        isEditing = true
    }

    private func cancelEdit() {
        isEditing = false
        editingContent = ""
    }

    private func saveEdit() {
        // 清空了就不存：空条目粘不出任何东西，也不是用户想要的结果
        guard !editingContent.isEmpty else { return }
        clipboardManager.saveEdit(editingContent, to: item, context: modelContext)
        isEditing = false
        textRefreshID = UUID()
    }

    // MARK: - Content Preview

    @ViewBuilder
    private var contentPreview: some View {
        if item.contentType == .image {
            if item.content != "[Image]", !item.isSingleFileBackedImage {
                // 多张图片一次复制：与快捷面板一致，列出全部文件而非只渲染第一张
                filePreview
            } else if ClipImagePreviewSource.resolve(from: item) != nil {
                zoomableImagePreview
            } else if item.content != "[Image]", item.imageData == nil {
                filePreview
            } else {
                zoomableImagePreview
            }
        } else {
            contentPreviewByType
        }
    }

    @ViewBuilder
    private var contentPreviewByType: some View {
        switch item.contentType {
        case .link:
            linkPreview
        case .video:
            if isSingleVideo { videoPreview } else { filePreview }
        case .audio:
            if isSingleFile { audioPreview } else { filePreview }
        case .file, .document, .archive, .application:
            filePreview
        case .color:
            colorPreview
        default:
            textPreviewContent
        }
    }

    private var isSingleFile: Bool {
        item.contentType.isFileBased && item.contentType != .image && !item.content.contains("\n")
    }

    private var detailTitle: String {
        guard item.contentType.isFileBased, item.contentType != .image else { return item.contentType.label }
        let paths = item.content.components(separatedBy: "\n").filter { !$0.isEmpty }
        guard let first = paths.first else { return item.contentType.label }
        let name = URL(fileURLWithPath: first).lastPathComponent
        if paths.count > 1 {
            return "\(name) +\(paths.count - 1)"
        }
        return name
    }

    private var isSingleVideo: Bool {
        item.contentType == .video && !item.content.contains("\n")
    }

    private var audioPreview: some View {
        AudioPlayerView(
            path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
            iconSize: 64,
            nameFont: .system(size: 15, weight: .medium)
        )
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var videoPreview: some View {
        VideoThumbnailView(
            path: item.content.trimmingCharacters(in: .whitespacesAndNewlines),
            storedThumbnail: item.imageData
        )
            .frame(maxHeight: 400)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private var editableTextPreview: some View {
        ClipTextEditor(
            hasRichText: item.richTextData != nil,
            text: editingContent,
            onTextChange: { editingContent = $0 },
            onEscape: { cancelEdit() }
        )
    }

    @State private var textRefreshID = UUID()

    private var textPreviewContent: some View {
        NativeTextView(
            text: item.content,
            richTextData: item.richTextData,
            richTextType: item.richTextType,
            allowRichRender: richTextPreviewEnabled,
            itemID: item.itemID
        )
            .id("\(item.persistentModelID)-\(textRefreshID)-\(item.content.hashValue)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @State private var colorDisplayFormat: ColorFormat?
    @State private var pickerColor: Color = .white

    @ViewBuilder
    private var colorPreview: some View {
        if let parsed = ColorConverter.parse(item.content) {
            let displayFmt = colorDisplayFormat ?? parsed.originalFormat
            VStack(spacing: 16) {
                Circle()
                    .fill(Color(nsColor: parsed.nsColor))
                    .frame(width: 120, height: 120)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                    .shadow(color: Color(nsColor: parsed.nsColor).opacity(0.4), radius: 16, y: 6)
                    .onTapGesture {
                        NSApp.activate(ignoringOtherApps: true)
                        let panel = NSColorPanel.shared
                        panel.color = parsed.nsColor
                        panel.setTarget(nil)
                        panel.level = .floating
                        panel.orderFrontRegardless()
                    }
                    .onReceive(NotificationCenter.default.publisher(for: NSColorPanel.colorDidChangeNotification)) { _ in
                        let nsC = NSColorPanel.shared.color.usingColorSpace(.sRGB) ?? NSColorPanel.shared.color
                        let updated = ColorConverter.from(nsColor: nsC)
                        let fmt = colorDisplayFormat ?? parsed.originalFormat
                        item.content = updated.formatted(fmt)
                        item.displayTitle = item.content
                    }

                Text(parsed.formatted(displayFmt))
                    .font(.system(size: 16, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                HStack(spacing: 8) {
                    ForEach(ColorFormat.allCases, id: \.self) { fmt in
                        Button {
                            colorDisplayFormat = fmt
                            item.content = parsed.formatted(fmt)
                            item.displayTitle = item.content
                        } label: {
                            Text(fmt.rawValue)
                                .font(.system(size: 11, weight: .medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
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
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear { pickerColor = Color(nsColor: parsed.nsColor) }
            .onChange(of: item.id) {
                colorDisplayFormat = nil
                if let p = ColorConverter.parse(item.content) {
                    pickerColor = Color(nsColor: p.nsColor)
                }
            }
        }
    }

    @ViewBuilder
    private var zoomableImagePreview: some View {
        ZoomableClipImagePreview(
            item: item, reveal: reveal,
            supplementalData: decodedLinkImageData,
            maxPixelSize: 1400,
            cornerRadius: 13
        )
    }

    @AppStorage("webPreviewEnabled") private var webPreviewEnabled = true
    @AppStorage("imageLinkPreviewEnabled") private var imageLinkPreviewEnabled = true
    @AppStorage("offlineModeEnabled") private var offlineModeEnabled = false
    @AppStorage("richTextPreviewEnabled") private var richTextPreviewEnabled = true

    @ViewBuilder
    private var linkPreview: some View {
        if item.prefersZoomableLinkImagePreview,
           ClipImagePreviewSource.resolve(from: item, supplementalData: decodedLinkImageData) != nil {
            zoomableImagePreview
                .task(id: item.persistentModelID) {
                    decodedLinkImageData = nil
                    guard item.imageData == nil,
                          DataImageURI.isBase64DataImageURI(item.content) else { return }
                    let content = item.content
                    let decoded = await Task.detached(priority: .userInitiated) {
                        DataImageURI.decodedImageData(from: content)
                    }.value
                    guard !Task.isCancelled else { return }
                    decodedLinkImageData = decoded
                }
        } else if let url = item.resolvedURL {
            if !offlineModeEnabled,
               (imageLinkPreviewEnabled && LinkMetadataFetcher.isImageURL(item.content)) || webPreviewEnabled {
                linkWebPreview(url: url)
            } else {
                linkStaticPreview(url: url)
            }
        }
    }

    @State private var isLinkButtonHovered = false

    @ViewBuilder
    private func linkStaticPreview(url: URL) -> some View {
        VStack(spacing: 12) {
            if let img = validFavicon(minSize: 32) {
                Image(nsImage: img)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 64, height: 64)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 48, weight: .light))
                    .foregroundStyle(.secondary)
                    .frame(width: 64, height: 64)
            }

            Text(url.absoluteString)
                .font(.system(size: 13))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)

            if let title = item.linkTitle {
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Button {
                NSWorkspace.shared.open(url)
            } label: {
                HStack(spacing: 4) {
                    Image(nsImage: defaultBrowserIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                    Text(L10n.tr("detail.openInBrowser"))
                        .font(.system(size: 12))
                }
                .foregroundStyle(isLinkButtonHovered ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .onHover { isLinkButtonHovered = $0 }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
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

    @ViewBuilder
    private func linkWebPreview(url: URL) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                if let data = item.faviconData, let img = NSImage(data: data) {
                    Image(nsImage: img)
                        .resizable()
                        .frame(width: 14, height: 14)
                } else {
                    Image(systemName: "link")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Text(item.content)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .textSelection(.enabled)
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("detail.openInBrowser"))
                Spacer()
            }
            .padding(.bottom, 10)

            WebPreviewView(url: url)
                .id(url)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private var filePreview: some View {
        let paths = item.content.components(separatedBy: "\n").filter { !$0.isEmpty }
        if paths.count == 1, let path = paths.first {
            SingleFilePreview(path: path, iconSize: 64, nameFont: .system(size: 15, weight: .medium))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            // Lazy on purpose: multi-thousand-file Finder copies would otherwise build
            // every FileRow (icon lookup each) in one body pass and freeze the app.
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                    FileRow(path: path, listThumbnail: index == 0 ? item.listThumbnailOfFirstFile : nil)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Phone Preview

    private var phonePreview: some View {
        let number = item.content.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 24) {
            Image(systemName: "phone.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.mint)

            Text(number)
                .font(.system(size: 28, weight: .semibold, design: .rounded))
                .textSelection(.enabled)

            HStack(spacing: 20) {
                detailPhoneButton(
                    icon: "phone.fill",
                    label: L10n.tr("phone.call"),
                    color: .green
                ) {
                    if let url = URL(string: "tel:\(number)") {
                        NSWorkspace.shared.open(url)
                    }
                }

                detailPhoneButton(
                    icon: "message.fill",
                    label: L10n.tr("phone.message"),
                    color: .blue
                ) {
                    if let url = URL(string: "sms:\(number)") {
                        NSWorkspace.shared.open(url)
                    }
                }

                detailPhoneButton(
                    icon: "doc.on.doc.fill",
                    label: L10n.tr("phone.copy"),
                    color: .orange
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(number, forType: .string)
                }
            }
        }
    }

    private func detailPhoneButton(icon: String, label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 18))
                    .foregroundStyle(color)
                    .frame(width: 48, height: 48)
                    .background(color.opacity(0.1), in: Circle())
                Text(label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .pointerCursor()
    }

    // MARK: - Properties Card

    private var propertiesCard: some View {
        ClipPropertiesView(item: item, fontSize: 12.5, studioImage: item.imageData != nil || item.isSingleFileBackedImage) { path in
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 14))
        .padding(.horizontal, 16)
        .padding(.bottom, 16)
    }

    // Keep recognition results inline. With no text yet, expose status and
    // retry from the caption, leaving the original preview at full width.
    private var useRecognitionButton: Bool {
        ocrEnabled && !item.isSensitive && !item.isMultiFileImage &&
        (item.imageData != nil || item.isSingleFileBackedImage) &&
        (showsRecognition || item.ocrText?.isEmpty != false)
    }

    private var ocrCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("OCR")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(accent.ink(dark: scheme == .dark))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent.color.opacity(0.12), in: Capsule())
                Text(ocrStatusText)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let text = item.ocrText, !text.isEmpty {
                    Button(L10n.tr("detail.ocr.copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        ToastCenter.shared.show(ToastDescriptor(message: L10n.tr("action.copied"), icon: .success))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                if OCRTaskCoordinator.shared.canRetry(item: item) {
                    Button(L10n.tr("detail.ocr.retry")) {
                        OCRTaskCoordinator.shared.retry(itemID: item.itemID)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 10)

            Group {
                if let text = item.ocrText, !text.isEmpty {
                    // 与快捷面板 OCR 卡片同一方案：TextKit 惰性排版（长文本不进
                    // SwiftUI 布局循环），全文显示，高度贴内容、120pt 封顶滚动。
                    NativeTextView(
                        text: text,
                        allowRichRender: false,
                        itemID: item.itemID,
                        fontSize: 12,
                        textColor: .labelColor
                    )
                    .id(item.persistentModelID)
                    .frame(height: ocrCardWidth > 0
                        ? min(max(NativeTextView.measuredHeight(text: text, width: ocrCardWidth, fontSize: 12), 36), 120)
                        : 56)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.width
                    } action: { width in
                        ocrCardWidth = width
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
                } else {
                    Text(ocrEmptyText)
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, minHeight: 56, alignment: .topLeading)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                }
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.primary.opacity(0.04))
        )
        .padding(.horizontal, 8)
        .padding(.vertical, 10)
    }

    private var ocrStatusText: String {
        switch item.resolvedOCRStatus {
        case .pending:
            return L10n.tr("detail.ocr.pending")
        case .processing:
            return L10n.tr("detail.ocr.processing")
        case .done:
            return L10n.tr("detail.ocr.ready")
        case .failed:
            return item.ocrErrorMessage ?? L10n.tr("detail.ocr.failed")
        case .skipped:
            return item.ocrText?.isEmpty == false ? L10n.tr("detail.ocr.ready") : L10n.tr("detail.ocr.empty")
        }
    }

    private var ocrEmptyText: String {
        switch item.resolvedOCRStatus {
        case .failed:
            return L10n.tr("detail.ocr.failed")
        case .processing, .pending:
            return L10n.tr("detail.ocr.processing")
        case .done, .skipped:
            return L10n.tr("detail.ocr.empty")
        }
    }

}

// MARK: - File Row with Hover

struct FileRow: View {
    let path: String
    /// The thumbnail the clip's list row already decoded, when this row is that same image
    /// (the first file of a multi-image clip) — shown as is, nothing generated.
    var listThumbnail: NSImage? = nil
    var onOpenInFinder: (() -> Void)?
    @State private var isHovered = false
    /// Image files show a thumbnail instead of the file icon, loaded in the background (see
    /// `ImageCache.fileThumbnail`); the icon stands in until it's there.
    @State private var thumbnail: NSImage?

    private static let THUMBNAIL_SIZE: CGFloat = 32

    private var isImageFile: Bool {
        ClipboardManager.IMAGE_EXTENSIONS.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
    }

    var body: some View {
        HStack(spacing: 8) {
            if let thumb = listThumbnail ?? thumbnail
                ?? (isImageFile ? ImageCache.shared.cachedFileThumbnail(forPath: path, size: Self.THUMBNAIL_SIZE) : nil) {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                Image(nsImage: systemIcon(forFile: path))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 20, height: 20)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Text(path)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer()
            if isHovered {
                Button {
                    onOpenInFinder?()
                    NSWorkspace.shared.selectFile(path, inFileViewerRootedAtPath: URL(fileURLWithPath: path).deletingLastPathComponent().path)
                } label: {
                    HStack(spacing: 3) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app"))
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 14, height: 14)
                        Text(L10n.tr("detail.openInFinder"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
        .padding(.leading, 6)
        .padding(.trailing, 12)
        .contentShape(Rectangle())
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
        )
        .onHover { isHovered = $0 }
        .task(id: path) {
            thumbnail = nil
            guard isImageFile, listThumbnail == nil,
                  ImageCache.shared.cachedFileThumbnail(forPath: path, size: Self.THUMBNAIL_SIZE) == nil else { return }
            let path = path
            let size = Self.THUMBNAIL_SIZE
            let loaded = await Task.detached(priority: .utility) {
                ImageCache.shared.fileThumbnail(forPath: path, size: size)
            }.value
            if !Task.isCancelled { thumbnail = loaded }
        }
    }
}

// MARK: - Single File Preview (Centered)

struct SingleFilePreview: View {
    let path: String
    var iconSize: CGFloat = 64
    var nameFont: Font = .system(size: 15, weight: .medium)
    /// Optional keyboard hint (e.g. "⌘O") shown next to the reveal button. The
    /// Quick Panel passes this so users see the shortcut; the main window omits it.
    var shortcutHint: String? = nil
    var onOpenInFinder: (() -> Void)?
    @State private var isButtonHovered = false

    private var finderAppIcon: NSImage {
        NSWorkspace.shared.icon(forFile: "/System/Library/CoreServices/Finder.app")
    }

    var body: some View {
        VStack(spacing: 12) {
            Image(nsImage: systemIcon(forFile: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: iconSize, height: iconSize)

            Text(URL(fileURLWithPath: path).lastPathComponent)
                .font(nameFont)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)

            Text(path)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
                .padding(.horizontal, 24)

            Button {
                onOpenInFinder?()
                let resolved = (path as NSString).expandingTildeInPath
                NSWorkspace.shared.selectFile(resolved, inFileViewerRootedAtPath: URL(fileURLWithPath: resolved).deletingLastPathComponent().path)
            } label: {
                HStack(spacing: 6) {
                    Image(nsImage: finderAppIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 16, height: 16)
                    Text(L10n.tr("detail.openInFinder"))
                        .font(.system(size: 12))
                    if let shortcutHint {
                        // Match the footer keycap style (footerKey) so it reads as a
                        // proper shortcut chip rather than a cramped monospaced tag.
                        Text(shortcutHint)
                            .font(.system(size: 11, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                            .padding(.leading, 2)
                    }
                }
                .foregroundStyle(isButtonHovered ? .primary : .secondary)
            }
            .buttonStyle(.plain)
            .onHover { isButtonHovered = $0 }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}
