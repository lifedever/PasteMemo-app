import SwiftUI
import AppKit

/// Fixed pitch keeps keyboard movement and pointer targets aligned.
enum ShelfCardMetrics {
    static let width: CGFloat = 198
    static let height: CGFloat = 156
    static let metaHeight: CGFloat = 33
    static let bodyHeight: CGFloat = height - metaHeight
    static let spacing: CGFloat = 10
    static let cornerRadius: CGFloat = 17

    static func isMultiFile(_ item: ClipItem) -> Bool {
        item.contentType.isFileBased && item.content.contains("\n")
    }
}

enum ShelfCardText {
    /// 卡片最多显示这么多字，再多也会被裁掉，不必交给排版
    static let previewLimit = 400

    static func preview(of item: ClipItem) -> String {
        String(item.content.prefix(previewLimit)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

}

/// 贴边条里的一张卡片。只负责画；选中、粘贴等行为由 QuickPanelView 处理。
struct ShelfCardView: View {
    let item: ClipItem
    /// 键盘焦点所在的卡片：粗描边
    let isFocused: Bool
    /// 被勾选进多选：细描边
    let isPicked: Bool
    /// 勾选顺序，从 1 开始；粘贴按这个顺序
    let pickOrder: Int?
    /// 按住 ⌘ 时显示的 ⌘1–9 编号
    var accessory: ClipRowAccessory = .time

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.studioAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var highlightedCode: AttributedString?
    @State private var characterCount: Int?

    private var width: CGFloat { ShelfCardMetrics.width }
    private var radius: CGFloat { ShelfCardMetrics.cornerRadius }

    var body: some View {
        VStack(spacing: 0) {
            face
                .frame(width: width, height: ShelfCardMetrics.bodyHeight, alignment: .topLeading)
                .clipShape(UnevenRoundedRectangle(topLeadingRadius: radius, topTrailingRadius: radius))
            metaLine
                .frame(width: width, height: ShelfCardMetrics.metaHeight)
        }
        .background(cardFill, in: RoundedRectangle(cornerRadius: radius))
        .overlay {
            if isFocused || isPicked {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder(accent.color.opacity(isFocused ? 1 : 0.66), lineWidth: isFocused ? 1.5 : 1)

            }
        }
        .overlay(alignment: .topTrailing) {
            if item.isPinned {
                Image(systemName: "pin.fill").font(.system(size: 11))
                    .foregroundStyle(accent.ink(dark: colorScheme == .dark))
                    .frame(width: 23, height: 23)
                    .modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: 9)))
                    .padding(8)
            }
        }
        .overlay(alignment: .topLeading) {
            if let pickOrder { pickBadge(pickOrder) }
        }
        .scaleEffect(reduceMotion || !isHovered ? 1 : 1.012)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isFocused)
        .contentShape(RoundedRectangle(cornerRadius: radius))
        .onHover { isHovered = $0 }
    }

    // MARK: - 卡片面

    @ViewBuilder
    private var face: some View {
        if item.isSensitive, !OptionKeyMonitor.shared.isOptionPressed {
            sensitiveFace
        } else if ShelfCardMetrics.isMultiFile(item) {
            fileFace
        } else {
            switch item.contentType {
            case .image: imageFace
            case .link: linkFace
            case .code: codeFace
            case .color:
                if let parsed = ColorConverter.parse(item.content) { colorFace(parsed) } else { textFace }
            case .file, .document, .archive, .application, .video, .audio: fileFace
            case .mixed:
                if item.imageData != nil { imageFace } else { textFace }
            default: textFace
            }
        }
    }

    private var textFace: some View {
        let text = ShelfCardText.preview(of: item)
        let parts = text.split(separator: "\n", maxSplits: 1)
        let title = item.displayTitle ?? parts.first.map(String.init) ?? text
        let body = title == parts.first.map(String.init) ? parts.dropFirst().joined() : text
        return snippet(title: title) {
            if !body.isEmpty { Text(body).lineLimit(3) }
        }
    }

    private func snippet<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            StudioGlyph(symbol: item.contentType.studioIcon, size: 14)
                .foregroundStyle(Color.secondary)
            Text(title)
                .font(.system(size: 14, weight: .regular))
                .lineLimit(2)
                .padding(.trailing, item.isPinned ? 14 : 0)
            content().font(.system(size: 12)).lineSpacing(2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 12)
        .padding(.top, 11)
        .mask(bottomFade)
    }

    private var linkFace: some View {
        snippet(title: item.linkTitle ?? linkHost) { Text(item.content).lineLimit(3) }
    }

    private var imageFace: some View {
        AsyncPreviewImageView(
            data: item.imageData,
            cacheKey: item.itemID,
            maxPixelSize: 320,
            cornerRadius: 0,
            thumbnailSize: 320,
            fallbackFileURL: item.imageData == nil ? item.sourceImageFileURL : nil,
            contentMode: .fill
        )
        .frame(width: width, height: ShelfCardMetrics.bodyHeight)
        .clipped()
        .allowsHitTesting(false)
    }

    private var codeFace: some View {
        snippet(title: item.displayTitle ?? item.resolvedCodeLanguage?.displayName ?? item.contentType.label) {
            Text(highlightedCode ?? AttributedString(codeSnippet))
                .font(.system(size: 10.5, design: .monospaced))
                .lineLimit(3)
        }
        .task(id: "\(item.itemID)-\(colorScheme == .dark)") { await highlightCode() }
    }

    private func colorFace(_ parsed: ParsedColor) -> some View {
        let color = Color(nsColor: parsed.nsColor)
        return VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 7).fill(color).frame(width: 28, height: 28)
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(.primary.opacity(0.08)))
            Text(item.content.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: 14, design: .monospaced)).lineLimit(2)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .help(parsed.formatted(parsed.alternateFormat))
    }

    private var fileFace: some View {
        let paths = filePaths
        return VStack(spacing: 10) {
            if paths.count > 1 {
                ZStack {
                    ForEach(Array(paths.prefix(3).enumerated()), id: \.offset) { index, path in
                        fileIcon(path, size: 40)
                            .rotationEffect(.degrees(Double(index - 1) * 10))
                            .offset(x: CGFloat(index - 1) * 14)
                    }
                }
                .frame(height: 48)
            } else {
                fileIcon(paths.first ?? "", size: 46)
            }
            Text(item.displayTitle ?? URL(fileURLWithPath: paths.first ?? "").lastPathComponent)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var sensitiveFace: some View {
        VStack(spacing: 8) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 22))
                .foregroundStyle(.orange)
            Text(SensitiveTextMask.partial(item.content))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 底栏

    /// 长按 ⌘ 时隐藏时间，有编号的卡片用编号替换来源图标。
    private var metaLine: some View {
        HStack(spacing: 5) {
            if case let .shortcut(shortcutNumber?) = accessory {
                Text("⌘\(shortcutNumber)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 4))
            } else if let icon = appIcon(forBundleID: item.sourceAppBundleID, name: item.sourceApp) {
                Image(nsImage: icon).resizable().frame(width: 14, height: 14)
            }
            Text(item.sourceApp ?? item.contentType.label)
                .lineLimit(1)
            Spacer(minLength: 2)
            if case .time = accessory {
                Text(formatTimeAgo(item.lastUsedAt)).lineLimit(1).monospacedDigit()
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .help(info ?? "")
        .task(id: item.itemID) { await countCharacters() }
    }

    private var info: String? {
        if item.isSensitive { return nil }
        if ShelfCardMetrics.isMultiFile(item) { return L10n.tr("shelf.card.files", filePaths.count) }
        switch item.contentType {
        case .image:
            guard let size = ImageAspectCache.pixelSize(for: item) else { return nil }
            return "\(Int(size.width))×\(Int(size.height))"
        case .link:
            return linkHost
        case .code:
            return item.resolvedCodeLanguage?.displayName
        case .file, .document, .archive, .application, .video, .audio:
            let ext = URL(fileURLWithPath: filePaths.first ?? "").pathExtension.uppercased()
            return ext.isEmpty ? nil : ext
        case .color:
            return nil
        case .mixed where item.imageData != nil:
            return nil
        default:
            return characterCount.map { L10n.tr("shelf.card.chars", $0) }
        }
    }

    /// 字数在后台数：粘贴过特别长的文字时，渲染时现数会卡
    private func countCharacters() async {
        guard characterCount == nil, !item.isSensitive else { return }
        let content = item.content
        let count = await Task.detached(priority: .utility) { content.count }.value
        guard !Task.isCancelled else { return }
        characterCount = count
    }

    private func pickBadge(_ order: Int) -> some View {
        Text("\(order)")
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(minWidth: 20, minHeight: 20)
            .background(accent.color, in: Circle())
            .shadow(color: accent.color.opacity(0.45), radius: 3, y: 1)
            .padding(6)
    }

    // MARK: - 小部件

    private var cardFill: Color {
        if isFocused || isPicked { return accent.color.opacity(0.16) }
        return Color.primary.opacity(isHovered ? 0.1 : 0.052)
    }

    private var bottomFade: LinearGradient {
        LinearGradient(stops: [.init(color: .black, location: 0.72), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
    }

    private var linkHost: String {
        guard let host = item.resolvedURL?.host() else { return item.content }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private var filePaths: [String] {
        item.content.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func fileIcon(_ path: String, size: CGFloat) -> some View {
        Image(nsImage: ImageCache.shared.fileIcon(forPath: path))
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }

    /// 卡片里只看得到前十几行，高亮也只高亮这一段
    private var codeSnippet: String {
        let lines = item.content.prefix(800).split(separator: "\n", omittingEmptySubsequences: false).prefix(14)
        return lines.joined(separator: "\n")
    }

    private func highlightCode() async {
        let snippet = codeSnippet
        let language = item.resolvedCodeLanguage ?? CodeDetector.detectLanguage(snippet) ?? .unknown
        let tokens = await SyntaxHighlightWorker.shared.highlight(code: snippet, language: language.hljsName)
        guard !Task.isCancelled else { return }
        let theme = colorScheme == .dark ? SyntaxTheme.dark : SyntaxTheme.light
        var result = AttributedString()
        for token in tokens {
            var piece = AttributedString(token.text)
            piece.foregroundColor = Color(nsColor: token.scope.map { theme.color(forScope: $0) } ?? theme.plain)
            result += piece
        }
        highlightedCode = result
    }
}
