import Foundation

struct PhraseSnapshot: Codable {
    struct Entry: Codable, Equatable {
        let id: UUID
        let text: String
        let sections: [String]
        let group: String?
        let recentUntil: Date?
        let device: UUID?
        let deviceName: String?
    }
    let version: Int
    let entries: [Entry]

    static func file() throws -> URL {
        guard let root = FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: "group.com.lifedever.pastememo.phrases"
        ) else { throw CocoaError(.fileNoSuchFile) }
        return root.appendingPathComponent("phrases.json")
    }

    static func read() throws -> [Entry] {
        let snapshot = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file()))
        guard snapshot.version == 2 else { throw CocoaError(.fileReadCorruptFile) }
        return snapshot.entries
    }
}
