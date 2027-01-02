import Foundation

/// Only display metadata crosses the connection. SourceVersion, bookmarks, directories
/// and target authority are always supplied locally, never decoded from a request.
struct FileOffer: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let revision: UUID
    let name: String
    let size: UInt64

    func check() throws {
        guard !["", ".", ".."].contains(name), !name.contains("/"), !name.contains("\0") else {
            throw TransferFault.invalidName
        }
        _ = try TransferBlock.count(at: 0, total: size)
    }
}

enum FileExchange {
    typealias SealHandler = @Sendable (Data) async throws -> Void
    typealias Progress = @Sendable (UInt64) async throws -> Void

    // One receiver-chosen session per connection. Acknowledgements advance
    // only after both the block and its local checkpoint have been synced.
    private struct Resume: Codable, Sendable {
        let version: Int
        let offer: FileOffer
        let session: UUID
        let offset: UInt64
    }
    private enum Reply: Codable, Sendable {
        case stored(UUID, UInt64)
        case delivered(UUID, Data)
    }
    private struct Seal: Codable, Sendable {
        let session: UUID
        let digest: Data
    }

    static func send(_ offer: FileOffer, from url: URL, version: SourceVersion,
                     over link: PairStream,
                     sealed: SealHandler = { _ in }, progress: Progress) async throws {
        do {
            try offer.check()
            let source = try TransferReader(localFile: url, matching: version)
            let resume = try await link.receive(Resume.self)
            guard resume.version == 1, resume.offer == offer, version.size == offer.size
            else { throw TransferFault.mismatchedJob }
            var offset = resume.offset
            _ = try TransferBlock.count(at: offset, total: offer.size)
            try await progress(offset)
            while let block = try source.read(at: offset, session: resume.session) {
                try Task.checkCancellation()
                try await link.send(block)
                let expected = offset + UInt64(block.bytes.count)
                guard case .stored(resume.session, expected) = try await link.receive(Reply.self)
                else { throw TransferFault.invalidBlock }
                offset = expected
                try await progress(offset)
            }
            try Task.checkCancellation()
            let digest = try source.digest()
            try await sealed(digest)
            try await link.send(Seal(session: resume.session, digest: digest))
            guard case .delivered(resume.session, digest) = try await link.receive(Reply.self)
            else { throw TransferFault.incomplete }
        } catch {
            link.close()
            throw error
        }
    }

    static func receive(_ offer: FileOffer, from peer: UUID, to directory: URL,
                        target: UUID, journal: URL, over link: PairStream,
                     sealed: SealHandler = { _ in }, progress: Progress) async throws {
        do {
            try offer.check()
            let session = UUID()
            let item = TransferItem(peer: peer, task: offer.id, item: offer.id, revision: offer.revision,
                                    target: target, name: offer.name, size: offer.size)
            let sink = try TransferWriter(item: item, destination: directory, journal: journal, session: session)
            try await progress(sink.verified)
            try await link.send(Resume(version: 1, offer: offer, session: session, offset: sink.verified))
            while sink.verified < offer.size {
                let block = try await link.receive(TransferBlock.self)
                try Task.checkCancellation()
                try sink.receive(block)
                try await progress(sink.verified)
                try await link.send(Reply.stored(session, sink.verified))
            }
            let seal = try await link.receive(Seal.self)
            guard seal.session == session else { throw TransferFault.mismatchedJob }
            try Task.checkCancellation()
            try sink.finish(expected: seal.digest)
            try await sealed(seal.digest)
            try await link.send(Reply.delivered(session, seal.digest))
        } catch {
            link.close()
            throw error
        }
    }
}
