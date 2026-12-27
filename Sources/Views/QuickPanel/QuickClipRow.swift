import SwiftUI

struct QuickClipRow: View {
    @AppStorage("settingsAccent") private var accent = SettingsAccent.orange
    let item: ClipItem
    let isSelected: Bool
    var titleWeight: Font.Weight? = .regular
    var accessory: ClipRowAccessory = .time
    var searchText: String = ""
    var compact: Bool = false
    /// 多选时这一行第几个粘贴（按勾选顺序）
    var pickNumber: Int? = nil

    static let headerHeight: CGFloat = 32
    static func rowHeight(compact: Bool) -> CGFloat { compact ? 44 : 60 }

    var body: some View {
        HStack(spacing: 0) {
            ClipRow(item: item, isSelected: isSelected, titleWeight: titleWeight,
                    layout: compact ? .compact : .quick, searchText: searchText, accessory: accessory)
            if let pickNumber {
                pickBadge(pickNumber)
                    .padding(.leading, 6)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: Self.rowHeight(compact: compact) - 4)
        .background(HistorySelection(selected: isSelected))
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .environment(\.studioAccent, accent)
    }

    private func pickBadge(_ number: Int) -> some View {
        Text("\(number)")
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(minWidth: 17, minHeight: 17)
            .background(accent.color, in: Circle())
    }
}
