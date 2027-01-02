import AppIntents
import SwiftData
import SwiftUI

@Model final class Record {
    @Attribute(.unique) var id: UUID
    var created: Date
    var text: String
    var kind: String
    var group: String = ""
    var deviceID: UUID?
    var sourceApp: String?
    var localOnly = false
    var lastUsed: Date?
    var favorite = false
    var pinned = false
    var phrase = false
    var onKeyboard = false
    var waitingToSend = false
    var source: String
    @Attribute(.externalStorage) var image: Data?
    var bookmark: Data?

    init(_ value: String, kind: String = "text", source: String = "local", id: UUID = UUID(), created: Date = Date()) {
        self.id = id
        self.created = created
        self.text = value
        self.kind = kind
        self.source = source
    }
}

@Model final class MobileGroup {
    @Attribute(.unique) var id: UUID
    var name: String
    var deviceID: UUID?
    var position: Int

    init(_ name: String, position: Int) {
        self.id = UUID()
        self.name = name
        self.position = position
    }
}

@MainActor enum Library {
    static let container = Result {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-PasteMemoNavigationFixture") {
            let database = try ModelContainer(for: Record.self, MobileGroup.self, configurations:
                ModelConfiguration(isStoredInMemoryOnly: true, groupContainer: .none, cloudKitDatabase: .none))
            let item = Record("Navigation sample")
            item.sourceApp = "Notes"
            database.mainContext.insert(item)
            try database.mainContext.save()
            return database
        }
        #endif
        return try ModelContainer(for: Record.self, MobileGroup.self, configurations: ModelConfiguration(groupContainer: .none, cloudKitDatabase: .none))
    }

    static func save(_ context: ModelContext) throws {
        do { try context.save() }
        catch { context.rollback(); throw error }
    }

    static func importShares(_ context: ModelContext) throws {
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: IncomingBatch.directory(), includingPropertiesForKeys: nil,
                                               options: .skipsHiddenFiles)
        for file in files where file.pathExtension == "json" {
            let batch = try JSONDecoder().decode(IncomingBatch.self, from: Data(contentsOf: file))
            guard batch.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            do {
                for item in batch.items {
                    let uuid = item.id
                    guard try context.fetchCount(FetchDescriptor<Record>(predicate: #Predicate { $0.id == uuid })) == 0 else { continue }
                    let row = Record(item.value, kind: item.kind.rawValue, source: "share", id: uuid, created: batch.created)
                    row.image = item.data
                    row.waitingToSend = batch.send
                    context.insert(row)
                }
                try context.save()
            } catch {
                context.rollback()
                throw error
            }
            try fm.removeItem(at: file)
        }
    }

    static func options(for device: UUID?) throws -> KeyboardAccess {
        guard let data = UserDefaults.standard.data(forKey: keyboardKey(device)) else { return KeyboardAccess() }
        return try JSONDecoder().decode(KeyboardAccess.self, from: data)
    }

    private static func keyboardKey(_ device: UUID?) -> String {
        "keyboard.access." + (device?.uuidString ?? "phone")
    }

    static func setAccess(_ access: KeyboardAccess, device: UUID?, context: ModelContext) throws {
        let data = try JSONEncoder().encode(access)
        try invalidateKeyboard()
        UserDefaults.standard.set(data, forKey: keyboardKey(device))
        try refreshKeyboard(context)
    }

    static func invalidateKeyboard() throws {
        let file = try PhraseSnapshot.file()
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    static func refreshKeyboard(_ context: ModelContext) throws {
        let now = Date()
        let macs = try ComputerLink.saved()
        var entries = [PhraseSnapshot.Entry]()
        for peer in [nil] + macs.map(Optional.some) {
            let id = peer?.id
            let access = try options(for: id)
            let oldest = access.recent ? now.addingTimeInterval(-86400) : Date.distantFuture
            let groups = Array(access.groupNames)
            let query = FetchDescriptor<Record>(predicate: #Predicate {
                $0.deviceID == id && !$0.localOnly && ($0.onKeyboard || $0.created >= oldest || groups.contains($0.group))
            }, sortBy: [SortDescriptor(\.created, order: .reverse)])
            for row in try context.fetch(query) {
                let keys = access.sections(text: row.text, group: row.group, phrase: row.phrase, pinned: row.pinned,
                                           authorized: row.onKeyboard, privateItem: row.localOnly, kind: row.kind,
                                           created: row.created, now: now)
                guard !keys.isEmpty else { continue }
                entries.append(.init(id: row.id, text: row.text, sections: keys.map(\.rawValue),
                                     group: keys.contains(.groups) ? row.group : nil,
                                     recentUntil: keys.contains(.recent) ? row.created.addingTimeInterval(86400) : nil,
                                     device: id, deviceName: peer.map { $0.name + " · " + $0.shortID }))
            }
        }
        let snapshot = PhraseSnapshot(version: 2, entries: entries)
        try JSONEncoder().encode(snapshot).write(to: PhraseSnapshot.file(), options: [.atomic, .completeFileProtection])
    }
}

struct SaveText: AppIntent {
    static var title: LocalizedStringResource = "intent.save"
    @Parameter(title: "intent.text") var text: String

    @MainActor func perform() async throws -> some IntentResult {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CocoaError(.validationMissingMandatoryProperty) }
        let context = try Library.container.get().mainContext
        context.insert(Record(text, source: "shortcut"))
        try Library.save(context)
        try Library.refreshKeyboard(context)
        return .result()
    }
}
