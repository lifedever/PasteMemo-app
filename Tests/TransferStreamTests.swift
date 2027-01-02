import Foundation
import CryptoKit
import Testing
@testable import PasteMemo

struct TransferStreamTests {
    private func exercise(_ count: Int, _ body: (URL, URL, URL, TransferItem, Data) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("source")
        let bytes = Data(repeating: 0x61, count: count)
        try bytes.write(to: url)
        let item = TransferItem(peer: UUID(), task: UUID(), item: UUID(), revision: UUID(),
                                target: UUID(), name: "新文件.mp4", size: UInt64(count))
        try body(url, root, root.appendingPathComponent("resume"), item, bytes)
    }

    @Test(arguments: [0, 1, TransferBlock.limit, TransferBlock.limit + 1, TransferBlock.limit * 2 + 333])
    func verifiedResumeAndAckLoss(_ count: Int) throws {
        try exercise(count) { source, dir, journal, item, bytes in
            let reader = try TransferReader(localFile: source)
            let id = UUID()
            do {
                let writer = try TransferWriter(item: item, destination: dir, journal: journal, session: id)
                if let first = try reader.read(at: 0, session: id) {
                    try writer.receive(first)
                    #expect(throws: TransferFault.invalidBlock) { try writer.receive(first) }
                }
            }
            let data = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            let part = try #require(data.first { $0.pathExtension == "part" })
            let f = try FileHandle(forWritingTo: part)
            try f.seekToEnd()
            try f.write(contentsOf: Data([42]))
            try f.close()
            let next = UUID()
            let writer = try TransferWriter(item: item, destination: dir, journal: journal, session: next)
            #expect(writer.verified == UInt64(min(count, TransferBlock.limit)))
            while let block = try reader.read(at: writer.verified, session: next) { try writer.receive(block) }
            let digest = try reader.digest()
            #expect(digest == Data(SHA256.hash(data: bytes)))
            #expect(throws: TransferFault.damagedFile) { try writer.finish(expected: Data()) }
            try writer.finish(expected: digest)
            let retry = try TransferWriter(item: item, destination: dir, journal: journal, session: UUID())
            #expect(retry.delivered)
            try retry.finish(expected: digest)
            #expect(try Data(contentsOf: dir.appendingPathComponent(item.name)) == bytes)
        }
    }

    @Test func cannotSpliceOrReplace() throws {
        try exercise(9) { source, dir, journal, item, bytes in
            let reader = try TransferReader(localFile: source)
            let id = UUID()
            let writer = try TransferWriter(item: item, destination: dir, journal: journal, session: id)
            let other = try #require(try reader.read(at: 0, session: UUID()))
            #expect(throws: TransferFault.invalidBlock) { try writer.receive(other) }
            let bad = TransferBlock(session: id, offset: 0, bytes: Data(repeating: 1, count: 9), digest: other.digest)
            #expect(throws: TransferFault.invalidBlock) { try writer.receive(bad) }
            #expect(throws: TransferFault.incomplete) { try writer.finish(expected: other.digest) }
            let wrong = TransferItem(peer: UUID(), task: item.task, item: item.item, revision: item.revision,
                                     target: item.target, name: item.name, size: item.size)
            #expect(throws: TransferFault.mismatchedJob) {
                try TransferWriter(item: wrong, destination: dir, journal: journal, session: id)
            }
            let first = try #require(try reader.read(at: 0, session: id))
            try writer.receive(first)
            let previous = dir.appendingPathComponent(item.name)
            try Data([5]).write(to: previous)
            #expect(throws: POSIXError.self) { try writer.finish(expected: first.digest) }
            #expect(try Data(contentsOf: previous) == Data([5]))
            try bytes.write(to: source, options: .atomic)
            #expect(throws: TransferFault.changedSource) { try reader.read(at: 0, session: id) }
            #expect(throws: TransferFault.changedSource) { try TransferReader(localFile: source, matching: reader.version) }
            let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            let part = try #require(files.first { $0.pathExtension == "part" })
            try Data(repeating: 1, count: 9).write(to: part)
            #expect(throws: TransferFault.damagedFile) {
                try TransferWriter(item: item, destination: dir, journal: journal, session: id)
            }
        }
    }

    @Test func pathSafetyAndLargeOffsets() throws {
        let offset: UInt64 = 400 * 1024 * 1024 * 1024
        #expect(try TransferBlock.count(at: offset, total: offset + 1) == 1)
        #expect(throws: TransferFault.invalidBlock) { try TransferBlock.count(at: 1, total: 2) }
        try exercise(0) { source, dir, journal, item, _ in
            let link = dir.appendingPathComponent("link")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
            #expect(throws: POSIXError.self) { try TransferReader(localFile: link) }
            for name in ["", ".", "..", "../outside", "x/y", "a\0b"] {
                let unsafe = TransferItem(peer: UUID(), task: item.task, item: item.item, revision: item.revision,
                                          target: item.target, name: name, size: item.size)
                #expect(throws: TransferFault.invalidName) {
                    try TransferWriter(item: unsafe, destination: dir, journal: journal, session: UUID())
                }
            }
        }
    }

    @Test func discardNeverTouchesFinalOrForeignFile() throws {
        try exercise(9) { _, dir, journal, item, _ in
            let fm = FileManager.default
            let final = dir.appending(path: item.name)
            try Data([123]).write(to: final)
            _ = try TransferWriter(item: item, destination: dir, journal: journal, session: UUID())
            let part = try #require(try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                .first { $0.pathExtension == "part" })
            let moved = dir.appending(path: "moved")
            try fm.moveItem(at: part, to: moved)
            try Data([42]).write(to: part)
            #expect(throws: TransferFault.damagedFile) {
                try TransferWriter.discard(item: item, destination: dir, journal: journal)
            }
            #expect(try Data(contentsOf: part) == Data([42]))
            try fm.removeItem(at: part)
            try fm.moveItem(at: moved, to: part)
            try TransferWriter.discard(item: item, destination: dir, journal: journal)
            #expect(!fm.fileExists(atPath: part.path))
            #expect(!fm.fileExists(atPath: journal.path))
            #expect(try Data(contentsOf: final) == Data([123]))
        }
    }
}
