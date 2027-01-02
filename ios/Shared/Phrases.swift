import Foundation

struct PhraseSnapshot: Codable {
    struct Entry: Codable {
        let id: UUID
        let text: String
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
        guard snapshot.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return snapshot.entries
    }
}
