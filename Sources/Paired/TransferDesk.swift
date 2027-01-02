import Foundation
import Combine

enum FileCommand: Codable, Sendable {
    case inventory
    case upload(FileOffer)
    case download(FileOffer, Data?)
}

enum FileDecision: Codable, Sendable {
    case offers([FileOffer])
    case saved(Data)
    case waiting, refused, accepted
}

struct FileJob: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let peer: UUID
    let offer: FileOffer
    let source: SourceVersion?
    var bookmark: Data?
    enum State: String, Codable { case waiting, ready, paused, declined, cancelled, done }
    var state: State
    var digest: Data?
    var outgoing: Bool { source != nil }

    func resolve() throws -> URL {
        guard let bookmark else { throw TransferFault.mismatchedJob }
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, bookmarkDataIsStale: &stale)
        guard !stale else { throw CocoaError(.fileReadNoPermission) }
        return url
    }
}

/// Local authorizations survive a disconnect. Never import a peer's bookmarks or local job IDs.
@MainActor final class TransferDesk: ObservableObject {
    static let shared = TransferDesk(root: URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "PasteMemo").appending(path: "FileTransfers"))
    private let root: URL
    private var index: URL { root.appending(path: "jobs.plist") }
    @Published private(set) var jobs: [FileJob] = []
    @Published private(set) var progress: [UUID: UInt64] = [:]
    @Published private(set) var issues: [UUID: String] = [:]
    @Published private(set) var storageIssue: String?
    private var revoked = Set<UUID>()
    private var running = [UUID: (PairStream, Task<Void, Error>)]()

    init(root: URL) {
        self.root = root
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: index.path) {
                jobs = try PropertyListDecoder().decode([FileJob].self, from: Data(contentsOf: index))
            }
        } catch { storageIssue = error.localizedDescription }
    }

    private func save(_ list: [FileJob]) throws {
        guard storageIssue == nil else { throw CocoaError(.fileReadCorruptFile) }
        try PropertyListEncoder().encode(list).write(to: index, options: .atomic)
        jobs = list
    }

    func items(for peer: UUID) -> [FileJob] { jobs.filter { $0.peer == peer } }

    private func update(_ item: FileJob) throws {
        guard let i = jobs.firstIndex(where: { $0.id == item.id }) else { throw TransferFault.mismatchedJob }
        var next = jobs
        next[i] = item
        try save(next)
    }

    @discardableResult func send(_ urls: [URL], to peer: UUID) throws -> [FileJob] {
        guard !revoked.contains(peer) else { throw TransferFault.mismatchedJob }
        let pending = try urls.map { url in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let version = try TransferReader(localFile: url).version
            let offer = FileOffer(id: UUID(), revision: UUID(), name: url.lastPathComponent, size: version.size)
            try offer.check()
            return FileJob(id: UUID(), peer: peer, offer: offer, source: version,
                           bookmark: try url.bookmarkData(options: .minimalBookmark), state: .ready)
        }
        try save(pending + jobs)
        return pending
    }

    func register(_ offer: FileOffer, from peer: UUID) throws -> FileJob {
        guard !revoked.contains(peer) else { throw TransferFault.mismatchedJob }
        try offer.check()
        if let known = jobs.first(where: { !$0.outgoing && $0.peer == peer && $0.offer.id == offer.id }) {
            guard known.offer == offer else { throw TransferFault.mismatchedJob }
            return known
        }
        let item = FileJob(id: UUID(), peer: peer, offer: offer, source: nil, bookmark: nil, state: .waiting)
        try save([item] + jobs)
        return item
    }

    func resume(_ item: FileJob) throws -> FileJob {
        if item.state != .paused { return item }
        try set(.ready, for: item)
        var job = item
        job.state = .ready
        return job
    }

    func accept(_ item: FileJob, in directory: URL) throws -> FileJob {
        guard jobs.contains(item), !item.outgoing, item.state == .waiting else { throw TransferFault.mismatchedJob }
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        var grant = item
        grant.bookmark = try directory.bookmarkData(options: .minimalBookmark)
        grant.state = .ready
        try update(grant)
        return grant
    }

    func set(_ state: FileJob.State, for job: FileJob) throws {
        guard jobs.contains(job), job.state != .done, job.state != .declined, job.state != .cancelled else { throw TransferFault.mismatchedJob }
        if state == .declined || state == .cancelled { try discard(job) }
        var item = job
        item.state = state
        if state == .declined || state == .cancelled || state == .done { item.bookmark = nil }
        try update(item)
        if state == .paused || state == .declined { stop(item.id) }
        issues[item.id] = nil
    }

    private func stop(_ id: UUID) {
        guard let (link, task) = running[id] else { return }
        task.cancel()
        link.close()
    }

    private func discard(_ job: FileJob) throws {
        let journal = root.appending(path: job.id.uuidString)
        guard !job.outgoing, job.state != .done, job.bookmark != nil,
              FileManager.default.fileExists(atPath: journal.path) else { return }
        let url = try job.resolve()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let offer = job.offer
        let item = TransferItem(peer: job.peer, task: offer.id, item: offer.id, revision: offer.revision,
                                target: job.id, name: offer.name, size: offer.size)
        try TransferWriter.discard(item: item, destination: url, journal: journal)
    }

    func revoke(_ peer: UUID) throws {
        revoked.insert(peer)
        let old = items(for: peer)
        for job in old { stop(job.id) }
        try save(jobs.filter { $0.peer != peer })
        for job in old where running[job.id] == nil { try discard(job) }
    }

    // A response may be lost after the atomic rename. Replay the stored digest,
    // without reopening a user's completed file or handing out a second copy.
    func serve(_ command: FileCommand, peer: UUID, link: PairStream) async throws {
        guard !revoked.contains(peer) else { throw TransferFault.mismatchedJob }
        let job: FileJob
        switch command {
        case .inventory:
            let offers = items(for: peer).filter { $0.outgoing && $0.state == .ready }.map(\.offer)
            try await link.send(FileDecision.offers(offers))
            return
        case .upload(let offer):
            job = try register(offer, from: peer)
            if job.state == .done, let digest = job.digest {
                try await link.send(FileDecision.saved(digest))
                return
            }
        case .download(let offer, let receipt):
            guard let known = items(for: peer).first(where: { $0.outgoing && $0.offer == offer }) else {
                try await link.send(FileDecision.refused)
                return
            }
            job = known
            if let receipt, receipt == job.digest, job.state == .ready {
                try set(.done, for: job)
                try await link.send(FileDecision.saved(receipt))
                return
            }
            if receipt != nil { throw TransferFault.mismatchedJob }
        }
        switch job.state {
        case .waiting, .paused: try await link.send(FileDecision.waiting)
        case .declined, .cancelled, .done: try await link.send(FileDecision.refused)
        case .ready:
            try await link.send(FileDecision.accepted)
            try await run(job, link: link)
        }
    }

    func refresh(peer: UUID, link: PairStream) async throws -> [FileJob] {
        try await link.send(PairEvent.files(.inventory))
        guard case .offers(let offers) = try await link.receive(FileDecision.self) else { throw PairFailure.unexpected }
        return try offers.map { try register($0, from: peer) }
    }

    func request(_ job: FileJob, peer: UUID, link: PairStream) async throws {
        guard job.peer == peer, jobs.contains(job),
              job.state == .ready || (job.outgoing && job.state == .waiting) || (!job.outgoing && job.state == .done)
        else { throw TransferFault.mismatchedJob }
        let command: FileCommand = job.outgoing ? .upload(job.offer) :
            .download(job.offer, job.state == .done ? job.digest : nil)
        try await link.send(PairEvent.files(command))
        let decision = try await link.receive(FileDecision.self)
        guard jobs.contains(job) else { throw TransferFault.mismatchedJob }
        switch decision {
        case .accepted:
            guard job.state != .done else { throw TransferFault.mismatchedJob }
            try await run(job, link: link)
        case .waiting:
            if job.outgoing { try set(.waiting, for: job) }
            else { throw PairFailure.unexpected }
        case .refused: try set(.declined, for: job)
        case .saved(let digest):
            guard job.digest == digest else { throw TransferFault.damagedFile }
            if job.outgoing { try set(.done, for: job) }
        case .offers: throw PairFailure.unexpected
        }
    }

    private func record(_ digest: Data, job: FileJob, link: PairStream) throws {
        guard running[job.id]?.0 === link, jobs.contains(job) else { throw CancellationError() }
        var next = job
        next.digest = digest
        if !job.outgoing { next.state = .done; next.bookmark = nil }
        try update(next)
    }

    private func note(_ count: UInt64, id: UUID, link: PairStream) throws {
        guard running[id]?.0 === link else { throw CancellationError() }
        progress[id] = count
    }

    private func run(_ job: FileJob, link: PairStream) async throws {
        let id = job.id
        guard jobs.contains(job), running[id] == nil else { throw TransferFault.mismatchedJob }
        let journal = root.appending(path: id.uuidString)
        progress[id] = 0
        issues[id] = nil
        let task = Task {
            let url = try job.resolve()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let seal: FileExchange.SealHandler = { digest in
                try Task.checkCancellation()
                try await self.record(digest, job: job, link: link)
            }
            let report: FileExchange.Progress = { count in
                try Task.checkCancellation()
                try await self.note(count, id: id, link: link)
            }
            if let version = job.source {
                try await FileExchange.send(job.offer, from: url, version: version, over: link,
                                            sealed: seal, progress: report)
            } else {
                try await FileExchange.receive(job.offer, from: job.peer, to: url, target: id,
                                               journal: journal, over: link, sealed: seal, progress: report)
            }
        }
        running[id] = (link, task)
        defer { running[id] = nil; progress[id] = nil }
        do {
            try await task.value
            try Task.checkCancellation()
            if job.outgoing, let current = jobs.first(where: { $0.id == id }), !task.isCancelled {
                try set(.done, for: current)
            }
        } catch {
            if task.isCancelled, revoked.contains(job.peer) { try discard(job) }
            if !task.isCancelled {
                issues[id] = transferMessage(error)
                throw error
            }
        }
    }
}
