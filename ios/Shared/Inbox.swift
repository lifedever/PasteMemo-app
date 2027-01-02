import Foundation

struct IncomingBatch: Codable {
    struct Item: Codable, Identifiable {
        enum Kind: String, Codable { case text, link, image, file }
        let id: UUID
        let kind: Kind
        let value: String
        var data: Data?
    }

    let version: Int
    let items: [Item]
    let send: Bool
    let created: Date

    static func directory() throws -> URL {
        let fm = FileManager.default
        guard let root = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.lifedever.pastememo.inbox")
        else { throw CocoaError(.fileNoSuchFile) }
        let folder = root.appendingPathComponent("Inbox", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func enqueue() throws {
        let url = try Self.directory().appendingPathComponent(UUID().uuidString + ".json")
        try JSONEncoder().encode(self).write(to: url, options: [.atomic, .completeFileProtection])
    }
}
