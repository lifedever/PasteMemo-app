import SwiftUI

/// 抽屉里的队列列表：标题（"队列 N"）+ 反转 / 清空 按钮 + 滚动列表（含拖放重排）。
struct RelayQueueList: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Bindable var manager: RelayManager
    let previewRule: AutomationRule?
    @State private var draggingItem: RelayItem?

    var body: some View {
        VStack(spacing: 0) {
            if manager.items.isEmpty {
                RelayEmptyState()
            } else {
                list
                    .background(Color.pm(scheme == .dark ? 0x303035 : 0xfcfcfd).opacity(0.78),
                                in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.08), lineWidth: 0.7)
                        .allowsHitTesting(false))
                    .padding(.horizontal, 11)
                    .padding(.bottom, 3)
            }
        }
    }

    /// The queue item's split page. Tracked by id, not position: the queue can move on
    /// (a paste, a reorder) while the window is open.
    private func split(_ item: RelayItem) {
        let id = item.id
        SplitWindowController.shared.show(source: .text(item.content)) { pieces in
            _ = manager.splitItem(id: id, into: pieces)
        }
    }

    @ViewBuilder private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(manager.items.enumerated()), id: \.element.id) { index, item in
                        RelayRow(
                            item: item,
                            previewRule: previewRule,
                            position: index + 1,
                            onJump: { jump(item) },
                            onDelete: { delete(item) },
                            onSplit: { split(item) }
                        )
                        .id(item.id)
                        .contentShape(Rectangle())
                        .onDrag {
                            draggingItem = item
                            return NSItemProvider(object: item.id.uuidString as NSString)
                        }
                        .onDrop(of: [.text], delegate: RelayDropDelegate(
                            targetIndex: index,
                            manager: manager,
                            draggingItem: $draggingItem
                        ))
                        .contextMenu {
                            if item.state != .current {
                                Button(L10n.tr("relay.setCurrent")) {
                                    jump(item)
                                }
                            }
                            if !item.isImage, !item.isFile, item.content.count > 1 {
                                Button(L10n.tr("relay.split")) { split(item) }
                            }
                            Button(L10n.tr("relay.delete"), role: .destructive) {
                                delete(item)
                            }
                        }
                    }
                }
                .padding(5)
            }
            .frame(height: min(228, CGFloat(manager.items.count) * 37 + 10))
            .onChange(of: manager.currentIndex) {
                if let current = manager.currentItem {
                    withAnimation(reduce ? nil : .easeOut(duration: 0.2)) {
                        proxy.scrollTo(current.id, anchor: .center)
                    }
                }
            }
            .onChange(of: manager.items.count) {
                if let last = manager.items.last {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(100))
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func jump(_ item: RelayItem) {
        if let index = manager.items.firstIndex(where: { $0.id == item.id }) {
            manager.jumpTo(index: index)
        }
    }

    private func delete(_ item: RelayItem) {
        if let index = manager.items.firstIndex(where: { $0.id == item.id }) {
            manager.deleteItem(at: index)
        }
    }
}
