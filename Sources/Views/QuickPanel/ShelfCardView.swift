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
                    .strokeBorder(accent.ink(dark: colorScheme == .dark).opacity(isFocused ? 1 : 0.66), lineWidth: isFocused ? 1.5 : 1)

            }
        }
        .overlay(alignment: .topTrailing) {
            if let pickOrder { pickBadge(pickOrder) }
        }
        .scaleEffect(reduceMotion || !isHovered ? 1 : 1.012)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isFocused)
        .contentShape(RoundedRectangle(cornerRadius: radius))
        .onHover { isHovered = $0 }
    }

    // MARK: - 卡片面

    private var cardTitle: String {
        if item.isSensitive { return SensitiveTextMask.partial(item.content) }
        if ShelfCardMetrics.isMultiFile(item) { return L10n.tr("shelf.card.files", filePaths.count) }
        if let title = item.displayTitle, !title.isEmpty { return title }
        if item.contentType == .link { return item.linkTitle ?? linkHost }
        if item.contentType.isFileBased, let path = filePaths.first {
            return URL(fileURLWithPath: path).lastPathComponent
        }
        return ShelfCardText.preview(of: item)
    }

    @ViewBuilder private var symbol: some View {
        if item.isSensitive {
            Image(systemName: "lock.shield")
        } else if item.imageData != nil || item.isSingleFileBackedImage {
            AsyncPreviewImageView(data: item.imageData, cacheKey: item.itemID,
                                  maxPixelSize: 96, cornerRadius: 7, thumbnailSize: 96,
                                  fallbackFileURL: item.imageData == nil ? item.sourceImageFileURL : nil,
                                  contentMode: .fill)
                .frame(width: 26, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 7))
        } else if item.contentType == .color, let color = ColorConverter.parse(item.content) {
            RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: color.nsColor))
        } else {
            StudioGlyph(symbol: item.contentType.studioIcon, size: 17)
        }
    }

    private var face: some View {
        VStack(alignment: .leading, spacing: 8) {
            symbol.frame(width: 26, height: 26)
                .font(.system(size: 17))
                .foregroundStyle(isFocused ? Color.primary : Color.secondary)
            Text(cardTitle)
                .font(.system(size: 15, weight: .regular))
                .lineSpacing(4).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - 底栏

    /// 长按 ⌘ 时隐藏时间，有编号的卡片用编号替换来源图标。
    private var metaLine: some View {
        HStack(spacing: 5) {
            Text(item.sourceApp ?? item.contentType.label)
                .font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 2)
            if item.isPinned {
                Image(systemName: "pin.fill").font(.system(size: 11))
                    .foregroundStyle(accent.ink(dark: colorScheme == .dark))
            }
            switch accessory {
            case .time:
                Text(formatTimeAgo(item.lastUsedAt)).lineLimit(1).monospacedDigit().fixedSize()
            case .shortcut(let number?):
                PanelKeycaps(keys: ["⌘ \(number)"])
            case .shortcut(nil): EmptyView()
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.bottom, 10)
        .help(info ?? "")
        .task(id: item.itemID) {
            if item.contentType == .image, !item.isSensitive, !item.isMultiFileImage {
                let value = await ClipRowMetrics.originalImage(for: item)
                if !Task.isCancelled { original = value }
            } else { await countCharacters() }
        }
    }

    @State private var original: ClipRowMetrics.ImageMetrics?

    private var info: String? {
        if item.isSensitive { return nil }
        if ShelfCardMetrics.isMultiFile(item) { return L10n.tr("shelf.card.files", filePaths.count) }
        switch item.contentType {
        case .image:
            guard let original else { return nil }
            return "\(original.width)×\(original.height)"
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

    private var linkHost: String {
        guard let host = item.resolvedURL?.host() else { return item.content }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private var filePaths: [String] {
        item.content.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
