import SwiftUI

struct QuickClipRow: View {
    @AppStorage("settingsAccent") private var accent = SettingsAccent.orange
    let item: ClipItem
    let isSelected: Bool
    var shortcutIndex: Int? = nil
    var searchText: String = ""
    var compact: Bool = false
    /// 多选时这一行第几个粘贴（按勾选顺序）
    var pickNumber: Int? = nil

    var body: some View {
        HStack(spacing: 0) {
            ClipRow(item: item, isSelected: isSelected, showGroupLabel: false, searchText: searchText, compact: compact)
            Spacer(minLength: 4)
            if let pickNumber {
                pickBadge(pickNumber)
                    .padding(.trailing, shortcutIndex == nil ? 0 : 6)
            }
            if let index = shortcutIndex {
                shortcutBadge(index)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: compact ? 38 : 49)
        .background(HistorySelection(selected: isSelected))
        .padding(.horizontal, 9)
        .padding(.vertical, compact ? 1 : 0.5)
        .environment(\.studioAccent, accent)
    }

    private func pickBadge(_ number: Int) -> some View {
        Text("\(number)")
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(minWidth: 17, minHeight: 17)
            .background(accent.color, in: Circle())
    }

    private func shortcutBadge(_ index: Int) -> some View {
        Text("⌘\(index)")
            .font(.system(size: 10, weight: .medium, design: .rounded))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }
}
