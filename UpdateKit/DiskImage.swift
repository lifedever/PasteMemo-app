import Foundation

extension UpdateTransaction {
    package func prepare(diskImage: URL) throws {
        let source = try mount(diskImage)
        defer { source.detach() }
        do { try prepare(from: source.app) }
        catch {
            // Only offer a manual install if the original on the read-only
            // volume passes the same checks as a staged update.
            try validate(source.app)
            throw Failure.manualInstall
        }
    }

    package func manualSource(diskImage: URL) throws -> URL {
        let source = try mount(diskImage)
        do {
            try validate(source.app)
            return source.app
        } catch {
            source.detach()
            throw error
        }
    }

    private func mount(_ diskImage: URL) throws -> (app: URL, detach: () -> Void) {
        // Let Disk Arbitration choose the actual mount point, including when
        // another image with the same volume name is already mounted.
        let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [])
        let data = try Self.diskTool(["attach", "-readonly", "-nobrowse", "-plist", diskImage.path])
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        guard let devices = plist?["system-entities"] as? [[String: Any]],
              let disk = devices.first?["dev-entry"] as? String else { throw Failure.wrongPackage }
        let mounts = devices.compactMap { $0["mount-point"] as? String }
        // A second attach of the same DMG can return an existing user mount.
        let detach = {
            if let mounted, !mounted.contains(where: { mounts.contains($0.path) }) {
                do { _ = try Self.diskTool(["detach", "-quiet", disk]) }
                catch { NSLog("UPDATE detach failed for %@: %@", disk, String(describing: error)) }
            }
        }
        guard let mount = mounts.first else {
            detach()
            throw Failure.wrongPackage
        }
        return (URL(fileURLWithPath: mount).appendingPathComponent("PasteMemo.app"), detach)
    }

    private static func diskTool(_ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure.wrongPackage }
        return data
    }
}
