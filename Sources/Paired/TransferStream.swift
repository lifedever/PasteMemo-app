import CryptoKit
import Darwin
import Foundation

enum TransferFault: Error, Equatable {
    case changedSource, mismatchedJob, invalidBlock, invalidName, damagedFile, incomplete
}

private func ioError() -> POSIXError {
    POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
}

struct TransferBlock: Sendable, Codable {
    // One verification block per acknowledgement. The transport can frame it in smaller pieces.
    static let limit = 4 * 1024 * 1024
    let session: UUID
    let offset: UInt64
    let bytes: Data
    let digest: Data

    static func count(at offset: UInt64, total: UInt64) throws -> Int {
        guard offset <= total, total <= Int64.max,
              offset == total || offset.isMultiple(of: UInt64(limit)) else { throw TransferFault.invalidBlock }
        return Int(min(UInt64(limit), total - offset))
    }
}

private func readExactly(_ file: FileHandle, at offset: UInt64, count: Int) throws -> Data {
    try file.seek(toOffset: offset)
    var result = Data()
    while result.count < count {
        guard let bytes = try file.read(upToCount: count - result.count), !bytes.isEmpty else {
            throw TransferFault.incomplete
        }
        result.append(bytes)
    }
    return result
}

private func hashPrefix(_ file: FileHandle, length: UInt64) throws -> SHA256 {
    var hash = SHA256()
    var position: UInt64 = 0
    while position < length {
        try Task.checkCancellation()
        let count = try TransferBlock.count(at: position, total: length)
        // FileHandle.read bridges through autoreleased NSData. This synchronous
        // loop also runs when resuming a large prefix, without an async yield.
        try autoreleasepool {
            hash.update(data: try readExactly(file, at: position, count: count))
        }
        position += UInt64(count)
    }
    return hash
}

/// Local metadata only. The peer sees an opaque revision, never this path or file identifier.
struct SourceVersion: Codable, Equatable, Sendable {
    let size: UInt64
    private let device: Int32
    private let inode: UInt64
    private let modified: [Int]
    private let changed: [Int]

    fileprivate init(_ info: stat) throws {
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { throw TransferFault.changedSource }
        size = UInt64(info.st_size)
        device = info.st_dev
        inode = info.st_ino
        modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
        changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
    }
}

final class TransferReader {
    private let url: URL
    private let file: FileHandle
    let version: SourceVersion

    init(localFile: URL, matching expected: SourceVersion? = nil) throws {
        url = localFile
        let fd = open(localFile.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ioError() }
        file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw ioError() }
        version = try SourceVersion(info)
        if let expected, version != expected { throw TransferFault.changedSource }
    }

    private func verify() throws {
        var info = stat()
        guard lstat(url.path, &info) == 0, try SourceVersion(info) == version else {
            throw TransferFault.changedSource
        }
    }

    func read(at offset: UInt64, session: UUID) throws -> TransferBlock? {
        try verify()
        let count = try TransferBlock.count(at: offset, total: version.size)
        if count == 0 { return nil }
        let bytes = try readExactly(file, at: offset, count: count)
        try verify()
        return TransferBlock(session: session, offset: offset, bytes: bytes, digest: Data(SHA256.hash(data: bytes)))
    }

    func digest() throws -> Data {
        try verify()
        let hash = try hashPrefix(file, length: version.size)
        try verify()
        return Data(hash.finalize())
    }
}

/// One file in a batch. peer, task and target are the local authorization's IDs.
/// journal is in the app's private store. Only the selected destination holds the payload.
struct TransferItem: Codable, Equatable, Sendable {
    let peer, task, item, revision, target: UUID
    let name: String
    let size: UInt64
}

final class TransferWriter {
    private struct Marker: Codable {
        let item: TransferItem
        let staging: String
        let volume: Int32
        let directory, inode: UInt64
        var verified: UInt64
        var prefix: Data
    }
    private let directory: FileHandle
    private let file: FileHandle
    private let journal: URL
    private let session: UUID
    private var marker: Marker
    private var hash: SHA256
    private(set) var delivered: Bool
    var verified: UInt64 { marker.verified }

    init(item: TransferItem, destination: URL, journal: URL, session: UUID) throws {
        guard !["", ".", ".."].contains(item.name), !item.name.contains("/"), !item.name.contains("\0")
        else { throw TransferFault.invalidName }
        _ = try TransferBlock.count(at: 0, total: item.size)
        self.journal = journal
        self.session = session
        let parent = open(destination.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
        guard parent >= 0 else { throw ioError() }
        directory = FileHandle(fileDescriptor: parent, closeOnDealloc: true)
        var dir = stat()
        guard fstat(parent, &dir) == 0 else { throw ioError() }
        if FileManager.default.fileExists(atPath: journal.path) {
            let saved = try JSONDecoder().decode(Marker.self, from: Data(contentsOf: journal))
            guard saved.item == item, dir.st_dev == saved.volume, dir.st_ino == saved.directory,
                  !saved.staging.contains("/"), !saved.staging.contains("\0"),
                  saved.staging.hasPrefix(".pastememo-") else { throw TransferFault.mismatchedJob }
            _ = try TransferBlock.count(at: saved.verified, total: item.size)
            marker = saved
            let flags = O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
            var fd = openat(parent, saved.staging, O_RDWR | flags)
            delivered = false
            if fd == -1, errno == ENOENT, saved.verified == item.size {
                // Rename succeeded before an acknowledgement was delivered.
                fd = openat(parent, item.name, O_RDONLY | flags)
                delivered = true
            }
            guard fd >= 0 else { throw ioError() }
            file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_ino == saved.inode,
                  st.st_dev == saved.volume, st.st_nlink == 1, st.st_size >= saved.verified,
                  !delivered || st.st_size == item.size else { throw TransferFault.damagedFile }
            hash = try hashPrefix(file, length: saved.verified)
            guard Data(hash.finalize()) == saved.prefix else { throw TransferFault.damagedFile }
            if st.st_size > saved.verified { try file.truncate(atOffset: saved.verified) }
        } else {
            let staging = ".pastememo-" + UUID().uuidString + ".part"
            let fd = openat(parent, staging, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw ioError() }
            file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0 else { throw ioError() }
            hash = SHA256()
            delivered = false
            marker = Marker(item: item, staging: staging, volume: dir.st_dev, directory: dir.st_ino,
                            inode: info.st_ino, verified: 0, prefix: Data(hash.finalize()))
            do { try JSONEncoder().encode(marker).write(to: journal, options: .withoutOverwriting) }
            catch {
                unlinkat(parent, staging, 0)
                throw error
            }
        }
    }

    /// Cancel only a local checkpoint's original staging inode. Never unlink the final name.
    static func discard(item: TransferItem, destination: URL, journal: URL) throws {
        let saved = try JSONDecoder().decode(Marker.self, from: Data(contentsOf: journal))
        guard saved.item == item, saved.staging.hasPrefix(".pastememo-"),
              saved.staging.hasSuffix(".part"), !saved.staging.contains("/"), !saved.staging.contains("\0")
        else { throw TransferFault.mismatchedJob }
        let parent = open(destination.path, O_DIRECTORY | O_NOFOLLOW | O_RDONLY | O_CLOEXEC)
        guard parent >= 0 else { throw ioError() }
        defer { close(parent) }
        var info = stat()
        guard fstat(parent, &info) == 0, info.st_dev == saved.volume, info.st_ino == saved.directory
        else { throw TransferFault.mismatchedJob }
        if fstatat(parent, saved.staging, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            guard info.st_mode & S_IFMT == S_IFREG, info.st_dev == saved.volume,
                  info.st_ino == saved.inode, info.st_nlink == 1 else { throw TransferFault.damagedFile }
            guard unlinkat(parent, saved.staging, 0) == 0 else { throw ioError() }
        } else if errno != ENOENT { throw ioError() }
        try FileManager.default.removeItem(at: journal)
    }

    func receive(_ block: TransferBlock) throws {
        let count = try TransferBlock.count(at: verified, total: marker.item.size)
        guard !delivered, block.session == session, block.offset == verified, count > 0,
              block.bytes.count == count, Data(SHA256.hash(data: block.bytes)) == block.digest else {
            throw TransferFault.invalidBlock
        }
        try file.seek(toOffset: verified)
        try file.write(contentsOf: block.bytes)
        try file.synchronize()
        var next = marker
        var digest = hash
        digest.update(data: block.bytes)
        next.verified += UInt64(count)
        next.prefix = Data(digest.finalize())
        try JSONEncoder().encode(next).write(to: journal, options: .atomic)
        let checkpoint = try FileHandle(forWritingTo: journal)
        try checkpoint.synchronize()
        try checkpoint.close()
        marker = next
        hash = digest
    }

    func finish(expected: Data) throws {
        guard verified == marker.item.size else { throw TransferFault.incomplete }
        guard marker.prefix == expected else { throw TransferFault.damagedFile }
        if delivered {
            guard Data(try hashPrefix(file, length: verified).finalize()) == expected else { throw TransferFault.damagedFile }
            return
        }
        try file.synchronize()
        let parent = directory.fileDescriptor
        var info = stat()
        guard Data(try hashPrefix(file, length: verified).finalize()) == expected,
              fstatat(parent, marker.staging, &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_dev == marker.volume, info.st_ino == marker.inode,
              info.st_size == verified, info.st_nlink == 1 else { throw TransferFault.damagedFile }
        try Task.checkCancellation()
        guard renameatx_np(parent, marker.staging, parent, marker.item.name, UInt32(RENAME_EXCL)) == 0
        else { throw ioError() }
        delivered = true
    }
}
