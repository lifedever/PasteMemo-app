import SwiftUI

struct QuickClipRow: View {
    @AppStorage("settingsAccent") private var accent = SettingsAccent.orange
    let item: ClipItem
    let isSelected: Bool
    var titleWeight: Font.Weight? = .regular
    var accessory: ClipRowAccessory = .time
    var searchText: String = ""
    var compact: Bool = false
    var showsInlineSource = false
    /// 多选时这一行第几个粘贴（按勾选顺序）
    var pickNumber: Int? = nil

    static let headerHeight: CGFloat = 32
    static func rowHeight(compact: Bool) -> CGFloat { compact ? 47 : 54 }

    var body: some View {
        HStack(spacing: 0) {
            ClipRow(item: item, isSelected: isSelected, titleWeight: titleWeight,
                    layout: compact ? .compact : .quick, searchText: searchText, accessory: accessory,
                    showsInlineSource: showsInlineSource)
            if let pickNumber {
                pickBadge(pickNumber)
                    .padding(.leading, 6)
            }
        }
        .padding(.leading, compact ? 14 : 12)
        .padding(.trailing, compact ? 16 : 12)
        .frame(height: Self.rowHeight(compact: compact))
        .background(HistorySelection(selected: isSelected))
        .padding(.leading, 10)
        .padding(.trailing, compact ? 10 : 8)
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
