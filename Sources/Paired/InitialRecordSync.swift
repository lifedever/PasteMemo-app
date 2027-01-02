import Foundation

/// Bounded traversal of one device's stable, ordered snapshot. Providers read
/// after the last committed item, never by offset in a changing collection.
struct InitialRecordSync: Sendable {
    struct Progress: Codable, Equatable, Sendable {
        var scanned = 0
        var selected = 0
        var textBytes: Int64 = 0
    }

    struct Checkpoint: Codable, Equatable, Sendable {
        let snapshot: UUID
        let policy: PairPreferences
        let destination: PairPreferences.Endpoint
        let asOf: Date
        var after: UUID?
        var progress = Progress()
    }

    // Performance tuning only. A single larger record still travels intact.
    static let pageSize = 128
    static let batchBytes = 512 * 1024

    let policy: PairPreferences
    let destination: PairPreferences.Endpoint
    /// Identifies the frozen source revision and any manual selection.
    let snapshot: UUID
    let asOf: Date

    /// Page by ID from a consistent snapshot, applying both budgets at
    /// the source before materializing text. Return [] only at end of input.
    typealias Read = @Sendable (UUID?, Int, Int) async throws -> [PairedClip]
    typealias Report = @Sendable (Progress) async -> Void
    typealias Save = @Sendable ([PairedClip], Checkpoint) async throws -> Void

    func estimate(read: Read, explicitlySelected: Set<UUID> = [],
                  report: Report = { _ in }) async throws -> Progress {
        try await process(resuming: nil, read: read, explicitlySelected: explicitlySelected,
                          report: report, save: { _, _ in }).progress
    }

    /// Save rows and cursor together. If cancelled during a save, finish the
    /// atomic write before checking cancellation again. Never prefetch pages.
    #if compiler(>=6.2)
    @concurrent
    #endif
    func process(resuming previous: Checkpoint?, read: Read, explicitlySelected: Set<UUID> = [],
                 report: Report = { _ in }, save: Save) async throws -> Checkpoint {
        var cursor = previous ?? Checkpoint(snapshot: snapshot, policy: policy,
                                            destination: destination, asOf: asOf)
        guard cursor.snapshot == snapshot, cursor.policy == policy,
              cursor.destination == destination, cursor.asOf == asOf else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var lastReport = ContinuousClock.now
        while true {
            try Task.checkCancellation()
            let page = try await read(cursor.after, Self.pageSize, Self.batchBytes)
            try Task.checkCancellation()
            if page.isEmpty {
                await report(cursor.progress)
                return cursor
            }
            guard page.last?.id != cursor.after else { throw CocoaError(.fileReadCorruptFile) }
            var rows = [PairedClip]()
            var bytes = 0
            for row in page {
                try Task.checkCancellation()
                if autoreleasepool(invoking: {
                    policy.allows(row, to: destination, explicit: explicitlySelected.contains(row.id), now: asOf)
                }) {
                    let cost = row.text.utf8.count + row.title.utf8.count
                    if !rows.isEmpty && bytes + cost > Self.batchBytes {
                        try Task.checkCancellation()
                        try await save(rows, cursor)
                        try Task.checkCancellation()
                        rows.removeAll(keepingCapacity: true)
                        bytes = 0
                    }
                    rows.append(row)
                    bytes += cost
                    cursor.progress.selected += 1
                    cursor.progress.textBytes += Int64(cost)
                }
                cursor.after = row.id
                cursor.progress.scanned += 1
            }
            try Task.checkCancellation()
            try await save(rows, cursor)
            if lastReport.duration(to: .now) >= .milliseconds(100) {
                await report(cursor.progress)
                lastReport = .now
            }
            await Task.yield()
        }
    }
}
