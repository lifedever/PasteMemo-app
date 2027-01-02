import Foundation
import SwiftData
import Testing
@testable import PasteMemo

@MainActor
struct HistoryUpgradeTests {
    @Test func localHistorySurvivesCloudEntitlements() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("PasteMemo.store")
        let schema = Schema([ClipItem.self, AutomationRule.self, SmartGroup.self])
        let image = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let originals = root.appendingPathComponent("Originals")
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: false)
        let original = originals.appendingPathComponent("migration-sample.png")
        try image.write(to: original)
        let ids = try autoreleasepool {
            let legacy = try ModelContainer(for: schema, configurations: [ModelConfiguration(url: file)])
            let context = legacy.mainContext
            let group = SmartGroup(name: "Migration sample", preservesItems: true)
            group.count = 1
            context.insert(group)
            let text = ClipItem(content: "PasteMemo-Migration-4C25", isFavorite: true, isPinned: true)
            text.groupName = group.name
            context.insert(text)
            let photo = ClipItem(content: "[Image]", contentType: .image, imageData: image,
                                 originalImageFilePath: original.path)
            photo.ocrStatus = OCRStatus.skipped.rawValue
            context.insert(photo)
            context.insert(AutomationRule(name: "Migration rule", enabled: false, isBuiltIn: false,
                                          triggerMode: .manual, conditions: [.contentType(.link)], actions: [.lowercased]))
            try context.save()
            return Set([text.itemID, photo.itemID])
        }
        for _ in 0..<2 {
            try autoreleasepool {
                let store = try ModelContainer(for: schema, configurations: [
                    ModelConfiguration(url: file, cloudKitDatabase: .none)
                ])
                let context = store.mainContext
                let rows = try context.fetch(FetchDescriptor<ClipItem>())
                #expect(Set(rows.map(\.itemID)) == ids)
                let text = try #require(rows.first { $0.content.contains("Migration-4C25") })
                #expect(text.isFavorite && text.isPinned)
                let groups = try context.fetch(FetchDescriptor<SmartGroup>())
                #expect(groups.count == 1 && groups.first?.name == text.groupName)
                let photo = try #require(rows.first { $0.originalImageFilePath == original.path })
                #expect(photo.imageData == image)
                let bytes = try Data(contentsOf: original)
                #expect(bytes == image)
                let rules = try context.fetch(FetchDescriptor<AutomationRule>())
                #expect(rules.count == 1 && rules.first?.name == "Migration rule")
            }
        }
    }
}
