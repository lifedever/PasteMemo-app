import AppKit
import SwiftUI

/// 单条接力队列的 Row：状态点 · 来源 App 图标 · 内容（可选二级 diff 预览）· current 时的
/// 粘贴后按键 glyph / hover 时的 [✂ 拆分] [🗑 删除] 工具按钮。
struct RelayRow: View {
    @Environment(\.studioAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    let item: RelayItem
    let previewRule: AutomationRule?
    var position = 1
    var onJump: (() -> Void)?
    @State private var previewing = false
    var onDelete: (() -> Void)?
    var onSplit: (() -> Void)?

    @State private var isHovering = false
    @AppStorage(RelayPostPasteKey.userDefaultsKey) private var postPasteKeyRaw = RelayPostPasteKey.none.rawValue

    /// 仅在规则条件匹配时返回 actions（和 `RelayRuleResolver.actionsApplying` 对齐）。
    private var effectivePreviewActions: [RuleAction] {
        guard let rule = previewRule, item.contentKind == .text else { return [] }
        guard item.content.utf8.count <= 64 * 1024 else { return [] }
        return RelayRuleResolver.matches(rule, item: item) ? rule.actions : []
    }

    private var previewText: String? {
        guard !effectivePreviewActions.isEmpty else { return nil }
        let processed = AutomationEngine.apply(effectivePreviewActions, to: item.content)
        guard processed != item.content else { return nil }
        return processed.replacingOccurrences(of: "\n", with: " ↵ ")
    }

    var body: some View {
        HStack(spacing: 8) {
            stateIndicator.frame(width: 16)
            RelayThumbnail(item: item, size: 24)
            Button { onJump?() } label: {
                contentColumn
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(StudioPress())
            .help(L10n.tr("relay.setCurrent"))
            trailingColumn
        }
        .frame(height: 37)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 10).fill(rowBackground))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(item.state == .current ? accent.color.opacity(0.23) : Color.clear, lineWidth: 1)
        )
        .onHover { isHovering = $0 }
        .animation(reduce ? nil : .easeOut(duration: 0.13), value: isHovering)
    }

    // MARK: - Subviews

    @ViewBuilder private var stateIndicator: some View {
        switch item.state {
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.green.opacity(0.8))
        case .current:
            Image(systemName: "return")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(accent.color)
        case .skipped:
            Image(systemName: "circle.slash")
                .font(.system(size: 10))
                .foregroundStyle(.secondary.opacity(0.6))
        case .pending:
            Text("\(position)").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var contentColumn: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.studioTitle)
                .lineLimit(1)
                .truncationMode(.middle)
                .font(.system(size: 12.5, weight: item.state == .current ? .semibold : .regular))
                .foregroundStyle(textColor)
                .strikethrough(item.state == .skipped, color: .secondary)
            if let preview = previewText {
                Text("→ " + preview)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var trailingColumn: some View {
        if item.state == .current, let glyph = postPasteKeyGlyph {
            StudioKey(text: glyph)
        }
        Menu {
            Button(L10n.tr("quick.preview")) { previewing = true }
            if item.state != .current {
                Button(L10n.tr("relay.setCurrent")) { onJump?() }
            }
            if !item.isImage, !item.isFile, item.content.count > 1 {
                Button(L10n.tr("relay.split")) { onSplit?() }
            }
            Button(L10n.tr("relay.delete"), role: .destructive) { onDelete?() }
        } label: {
            Image(systemName: "ellipsis").frame(width: 23, height: 25).contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(.secondary)
        .accessibilityLabel(L10n.tr("quick.actions"))
        .popover(isPresented: $previewing) { RelayItemPreview(item: item) }
        Image(systemName: "circle.grid.2x2.fill")
            .font(.system(size: 9)).foregroundStyle(.secondary).accessibilityHidden(true)
    }

    private var textColor: Color {
        switch item.state {
        case .done: return .secondary
        case .current: return accent.ink(dark: scheme == .dark)
        case .skipped: return .secondary.opacity(0.6)
        case .pending: return .primary.opacity(0.85)
        }
    }

    private var rowBackground: Color {
        if item.state == .current {
            return accent.color.opacity(0.12)
        }
        return isHovering ? Color.primary.opacity(0.04) : Color.clear
    }

    private var postPasteKeyGlyph: String? {
        guard let key = RelayPostPasteKey(rawValue: postPasteKeyRaw), key != .none else { return nil }
        switch key {
        case .none: return nil
        case .return: return "⏎"
        case .tab: return "⇥"
        case .space: return "␣"
        case .up: return "↑"
        case .down: return "↓"
        case .left: return "←"
        case .right: return "→"
        }
    }
}

@MainActor
extension RelayItem {
    var studioTitle: String {
        if isFile { return displayName }
        if isImage { return content == "[Image]" ? ClipContentType.image.label : URL(fileURLWithPath: content).lastPathComponent }
        return content.prefix(500).split(separator: "\n").first.map(String.init) ?? String(content.prefix(500))
    }

    var studioSubtitle: String {
        if !isFile, !isImage {
            let parts = content.prefix(500).split(separator: "\n", maxSplits: 1)
            if parts.count == 2 { return String(parts[1]) }
        }
        if let id = sourceAppBundleID, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            return FileManager.default.displayName(atPath: url.path)
        }
        return (isImage ? ClipContentType.image : isFile ? .file : .text).label
    }
}

struct RelayThumbnail: View {
    let item: RelayItem
    let size: CGFloat

    var body: some View {
        Group {
            if item.isImage, let data = item.imageData {
                AsyncPreviewImageView(data: data, cacheKey: item.id.uuidString,
                                      maxPixelSize: 96, thumbnailSize: 80, contentMode: .fill)
            } else {
                StudioGlyph(symbol: item.isFile ? "doc" : item.isImage ? "photo" : "textformat", size: size * 0.45)
                    .foregroundStyle(Color.pm(0x7686a4))
            }
        }
        .frame(width: size, height: size)
        .background(size > 24 ? Color(nsColor: .controlBackgroundColor).opacity(0.85) : Color.primary.opacity(0.065))
        .clipShape(RoundedRectangle(cornerRadius: size * 0.25))
        .shadow(color: .black.opacity(size > 24 ? 0.12 : 0), radius: 2, y: 1)
        .help(item.sourceAppBundleID ?? item.studioTitle)
    }
}

struct RelayItemPreview: View {
    let item: RelayItem
    var body: some View {
        Group {
            if item.isImage {
                AsyncPreviewImageView(data: item.imageData, cacheKey: item.id.uuidString)
            } else {
                ScrollView {
                    Text(item.content).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(16).frame(width: 340, height: 250)
        .modifier(StudioEntrance(kind: .popup))
    }
}
