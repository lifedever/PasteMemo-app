import Foundation
import Testing
@testable import PasteMemo

struct InitialRecordSyncTests: Sendable {
    private let pair = UUID()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private actor Source {
        let total: Int
        let pair: UUID
        var checkpoint: InitialRecordSync.Checkpoint?
        var readCount = 0
        var savedCount = 0
        var peakPage = 0
        var reports = 0

        init(total: Int, pair: UUID) { self.total = total; self.pair = pair }

        func read(after: UUID?, limit: Int) throws -> [PairedClip] {
            // The writer must commit before a new page can be read.
            #expect(after == checkpoint?.after)
            #expect(savedCount == readCount)
            let n = min(limit, total - readCount)
            peakPage = max(peakPage, n)
            readCount += n
            return (0..<n).map { _ in PairedClip(id: UUID(), pair: pair, created: .now, text: "Today at noon") }
        }

        func save(_ rows: [PairedClip], _ end: InitialRecordSync.Checkpoint) {
            savedCount += rows.count
            checkpoint = end
        }

        func progress(_: InitialRecordSync.Progress) { reports += 1 }
    }

    @Test func backpressureAndResume() async throws {
        let run = InitialRecordSync(policy: PairPreferences(id: pair, name: "Mac", direction: .both, scope: .all),
                                    destination: .phone, snapshot: UUID(), asOf: now)
        let total = 4097
        let source = Source(total: total, pair: pair)
        let first = Task {
            try await run.process(resuming: nil, read: { id, size, _ in try await source.read(after: id, limit: size) }) {
                await source.save($0, $1)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await #expect(throws: CancellationError.self) { _ = try await first.value }
        let checkpoint = try #require(await source.checkpoint)
        #expect(checkpoint.progress.scanned == InitialRecordSync.pageSize)
        let saved = try JSONEncoder().encode(checkpoint)
        let restored = try JSONDecoder().decode(InitialRecordSync.Checkpoint.self, from: saved)
        let end = try await run.process(resuming: restored,
            read: { id, size, _ in try await source.read(after: id, limit: size) },
            report: { await source.progress($0) }, save: { await source.save($0, $1) })
        #expect(end.progress.scanned == total && end.progress.selected == total)
        #expect(await source.savedCount == total)
        #expect(await source.peakPage == InitialRecordSync.pageSize)
        #expect(await source.reports > 0)
    }

    @Test func previewMatchesCommittedScopeAndSkipsPrivateItems() async throws {
        let prefs = PairPreferences(id: pair, name: "Mac", direction: .both, scope: .pinned)
        let run = InitialRecordSync(policy: prefs, destination: .phone, snapshot: UUID(), asOf: now)
        let allowed = PairedClip(id: UUID(), pair: pair, created: now, text: "绿色", title: "A", pinned: true)
        let rest = [
            PairedClip(id: UUID(), pair: pair, created: now, text: "验证码 810930", pinned: true),
            PairedClip(id: UUID(), pair: UUID(), created: now, text: "Other Mac", pinned: true),
            PairedClip(id: UUID(), pair: pair, created: now, text: "Not pinned")
        ]
        let read: InitialRecordSync.Read = { after, _, _ in
            if after == nil { return rest }
            return after == rest.last?.id ? [allowed] : []
        }
        let estimate = try await run.estimate(read: read)
        #expect(estimate == .init(scanned: 4, selected: 1, textBytes: 7))
        let end = try await run.process(resuming: nil, read: read) { rows, cursor in
            if cursor.after == rest.last?.id { #expect(rows.isEmpty) }
            else { #expect(rows == [allowed]) }
        }
        #expect(end.progress == estimate)
        let other = InitialRecordSync(policy: prefs, destination: .mac, snapshot: run.snapshot, asOf: now)
        await #expect(throws: CocoaError.self) {
            _ = try await other.process(resuming: end, read: read) { _, _ in Issue.record("wrong direction") }
        }
    }

    @Test func failedSaveStopsBeforeReadingNextPage() async {
        let run = InitialRecordSync(policy: PairPreferences(id: pair, name: "Mac", direction: .toMac, scope: .all),
                                    destination: .mac, snapshot: UUID(), asOf: now)
        await #expect(throws: CocoaError(.fileWriteOutOfSpace)) {
            _ = try await run.process(resuming: nil, read: { after, _, _ in
                #expect(after == nil)
                return [PairedClip(id: UUID(), pair: pair, created: now, text: "Keep me")]
            }) { _, _ in throw CocoaError(.fileWriteOutOfSpace) }
        }
    }
}
