import SwiftUI
import SwiftData
import Testing
@testable import PasteMemo

@MainActor
struct ShelfCardMetricsTests {
    @Test("Shelf cards keep the prototype pitch for every type", arguments: [
        ClipContentType.text, .link, .code, .color, .image, .file
    ])
    func card(_ kind: ClipContentType) throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let item = ClipItem(content: kind == .color ? "#ABCDEF" : "PasteMemo", contentType: kind)
        db.mainContext.insert(item)
        for sensitive in [false, true] {
            item.isSensitive = sensitive
            let view = ShelfCardView(item: item, isFocused: true, isPicked: false, pickOrder: nil)
                .modelContainer(db)
            #expect(NSHostingView(rootView: view).fittingSize == CGSize(width: 198, height: 156))
        }
    }

    @Test("Long and multiline records do not move the next hit target")
    func pitch() throws {
        _ = NSApplication.shared
        let db = try ModelContainer(for: ClipItem.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        for text in ["a", "first\nsecond\nthird", String(repeating: "长", count: 120)] {
            let item = ClipItem(content: text, contentType: .text)
            db.mainContext.insert(item)
            let view = ShelfCardView(item: item, isFocused: false, isPicked: true, pickOrder: 1)
                .modelContainer(db)
            #expect(NSHostingView(rootView: view).fittingSize.width + ShelfCardMetrics.spacing == 208)
        }
    }
}
