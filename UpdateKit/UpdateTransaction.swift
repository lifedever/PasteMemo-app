import Foundation
import Security
import MachO

/// Keep both applications on the installation volume. The running app is never
/// edited in place. Before the exchange slot holds the candidate, afterwards
/// it holds the entire previous version, including its original signature.
package struct UpdateTransaction: Sendable {
    package let installed: URL
    package let id: UUID
    package let version: String
    package let background: Bool

    package init(installed: URL, version: String, background: Bool, id: UUID = UUID()) {
        self.installed = installed
        self.version = version
        self.background = background
        self.id = id
    }

    package var directory: URL {
        installed.deletingLastPathComponent().appendingPathComponent(".PasteMemo-update-" + id.uuidString)
    }
    var slot: URL { directory.appendingPathComponent("PasteMemo.app") }

    package enum Failure: Error {
        case wrongPackage, invalidSignature, invalidParent, helperUnavailable, manualInstall, changedInstallation
    }

    package func prepare(from source: URL) throws {
        try stage(from: source, validate: validate)
    }

    func stage(from source: URL,
               copy: (URL, URL) throws -> Void = FileManager.default.copyItem(at:to:),
               validate: (URL) throws -> Void) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        do {
            try copy(source, slot)
            try validate(slot)
        } catch {
            discardSlot()
            throw error
        }
    }

    static func info(_ app: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw Failure.wrongPackage }
        return info
    }

    #if arch(arm64)
    static let cpuType = CPU_TYPE_ARM64
    #else
    static let cpuType = CPU_TYPE_X86_64
    #endif

    func validate(_ candidate: URL) throws {
        let info = try Self.info(candidate)
        let current = try Self.info(installed)
        var isDirectory = ObjCBool(false)
        guard let identifier = current["CFBundleIdentifier"] as? String,
              info["CFBundleIdentifier"] as? String == identifier,
              info["CFBundleShortVersionString"] as? String == version,
              info["CFBundleExecutable"] as? String == "PasteMemo",
              FileManager.default.isExecutableFile(atPath: candidate.appendingPathComponent("Contents/MacOS/PasteMemo").path),
              ["Contents/Resources", ""].contains(where: { base in
                  let bundle = candidate.appendingPathComponent(base).appendingPathComponent("PasteMemo_PasteMemo.bundle")
                  return FileManager.default.fileExists(atPath: bundle.path, isDirectory: &isDirectory) && isDirectory.boolValue
              })
        else { throw Failure.wrongPackage }

        let distribution = UpdateDistribution(info: current)
        if distribution != .legacy {
            guard let previous = current["CFBundleShortVersionString"] as? String,
                  SemanticVersion.isNewer(remote: version, current: previous),
                  ["PasteMemo", "pastememo-update"].allSatisfy({ name in
                      let file = candidate.appendingPathComponent("Contents/MacOS/" + name)
                      let architectures = CFBundleCopyExecutableArchitecturesForURL(file as CFURL) as? [NSNumber]
                      return FileManager.default.isExecutableFile(atPath: file.path) &&
                          architectures?.contains(NSNumber(value: Self.cpuType)) == true
                  })
            else { throw Failure.wrongPackage }
        }

        // Match the running distribution's designated requirement, including its
        // signing identity, without tying future certificate renewals to a hash.
        var original, replacement: SecStaticCode?
        var requirement: SecRequirement?
        let none = SecCSFlags()
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(installed as CFURL, none, &original) == errSecSuccess,
              let original,
              SecCodeCopyDesignatedRequirement(original, none, &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCreateWithPath(candidate as CFURL, none, &replacement) == errSecSuccess,
              let replacement else { throw Failure.invalidSignature }
        try distribution.verify(original: original, replacement: replacement,
                                target: UpdateDistribution(info: info), flags: strict,
                                matchesOriginal: SecStaticCodeCheckValidity(replacement, strict, requirement) == errSecSuccess)
    }

    package func discardSlot() {
        do { try FileManager.default.removeItem(at: directory) }
        catch { NSLog("UPDATE cleanup failed: %@", String(describing: error)) }
    }

    static func exchange(_ a: URL, _ b: URL) throws {
        guard renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func identity(_ url: URL) throws -> UInt64 {
        var st = stat()
        guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else {
            throw Failure.changedInstallation
        }
        return st.st_ino
    }

    enum Launch { case ready, failed, unconfirmed }
    enum Result: Equatable { case installed, restored, retainedBackup, recoveryNeeded }

    @MainActor
    func finish(original: UInt64, candidate: UInt64,
                beforeInstall: () throws -> Void = {},
                swap: (URL, URL) throws -> Void = Self.exchange,
                launch: (URL, Bool) async -> Launch) async -> Result {
        do {
            guard try identity(installed) == original, try identity(slot) == candidate else {
                throw Failure.changedInstallation
            }
            try beforeInstall()
            try swap(installed, slot)
        } catch {
            NSLog("UPDATE exchange failed: %@", String(describing: error))
            guard (try? identity(installed)) == original else { return .recoveryNeeded }
            if (try? identity(slot)) == candidate { discardSlot() }
            return await launch(installed, background) == .ready ? .restored : .recoveryNeeded
        }

        switch await launch(installed, background) {
        case .ready:
            guard (try? identity(installed)) == candidate, (try? identity(slot)) == original else {
                return .recoveryNeeded
            }
            discardSlot()
            return .installed
        case .unconfirmed:
            // Never replace a slow but live process underneath the user.
            return .retainedBackup
        case .failed:
            do {
                guard try identity(installed) == candidate, try identity(slot) == original else {
                    throw Failure.changedInstallation
                }
                try swap(installed, slot)
            } catch {
                NSLog("UPDATE recovery needed at %@: %@", slot.path, String(describing: error))
                return .recoveryNeeded
            }
            discardSlot()
            return await launch(installed, background) == .ready ? .restored : .recoveryNeeded
        }
    }
}
