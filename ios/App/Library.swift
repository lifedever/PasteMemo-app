import AppIntents
import SwiftData
import SwiftUI

@Model final class Record {
    @Attribute(.unique) var id: UUID
    var created: Date
    var text: String
    var kind: String
    var group: String = ""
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

@MainActor enum Library {
    static let container = Result {
        try ModelContainer(for: Record.self, configurations: ModelConfiguration(groupContainer: .none, cloudKitDatabase: .none))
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

    static func refreshKeyboard(_ context: ModelContext) throws {
        let rows = try context.fetch(FetchDescriptor<Record>(predicate: #Predicate { $0.phrase && $0.onKeyboard },
                                                              sortBy: [SortDescriptor(\.created, order: .reverse)]))
        let snapshot = PhraseSnapshot(version: 1, entries: rows.map { .init(id: $0.id, text: $0.text) })
        try JSONEncoder().encode(snapshot).write(to: PhraseSnapshot.file(), options: [.atomic, .completeFileProtection])
    }

    static func change(_ row: Record, in context: ModelContext, _ apply: () -> Void) throws {
        let wasShared = row.onKeyboard
        // Invalidate before a revocation. Failed writes must not leave a revoked phrase visible.
        if wasShared {
            let file = try PhraseSnapshot.file()
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        }
        apply()
        let update = wasShared || (!row.isDeleted && row.onKeyboard)
        try save(context)
        if update { try refreshKeyboard(context) }
    }
}

struct SaveText: AppIntent {
    static var title: LocalizedStringResource = "intent.save"
    @Parameter(title: "intent.text") var text: String

    @MainActor func perform() async throws -> some IntentResult {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CocoaError(.validationMissingMandatoryProperty) }
        let context = ModelContext(try Library.container.get())
        context.insert(Record(text, source: "shortcut"))
        try Library.save(context)
        return .result()
    }
}
