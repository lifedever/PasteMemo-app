import Foundation
import Testing
@testable import UpdateKit
@testable import PasteMemo

@MainActor
struct UpdateTransactionTests {
    @Test(arguments: [false, true])
    func startupReceiptWorksWithoutAnInstallationSideWrite(background: Bool) throws {
        let fixture = try Fixture(background: background)
        defer { fixture.clean() }
        let job = fixture.update
        let receipt = UpdateTransaction.LaunchReceipt(job, cache: fixture.root)
        try receipt.prepare()
        #expect(!receipt.matches(pid: 123))
        #expect(throws: (any Error).self) { try receipt.prepare() }
        try receipt.write(pid: 123, userReceipt: true)
        #expect(receipt.matches(pid: 123))
        #expect(!receipt.matches(pid: 124))
        #expect(throws: (any Error).self) { try receipt.write(pid: 124, userReceipt: true) }
        #expect(!FileManager.default.fileExists(atPath: job.directory.path))
        let other = UpdateTransaction(installed: job.installed, version: job.version, background: background)
        #expect(!UpdateTransaction.LaunchReceipt(other, cache: fixture.root).matches(pid: 123))
        receipt.clean()
        #expect(!FileManager.default.fileExists(atPath: receipt.folder.path))
        #expect(!receipt.matches(pid: 123))
    }

    @Test func compatibilityWithOldHelperAndOldClient() throws {
        let fixture = try Fixture(background: false)
        defer { fixture.clean() }
        _ = try fixture.stage()
        let job = fixture.update
        let receipt = UpdateTransaction.LaunchReceipt(job, cache: fixture.root)
        try receipt.write(pid: 99, userReceipt: false)
        #expect(try Data(contentsOf: job.directory.appendingPathComponent("ready")) == Data("99".utf8))
        try receipt.prepare()
        defer { receipt.clean() }
        #expect(receipt.matches(pid: 99))
        #expect(!receipt.matches(pid: 100))
        try receipt.write(pid: 100, userReceipt: true)
        #expect(!receipt.matches(pid: 99))
        #expect(receipt.matches(pid: 100))
    }

    private struct Fixture {
        let root: URL
        let update: UpdateTransaction
        let source: URL
        let original: UInt64

        init(background: Bool) throws {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("更新 ' $() " + UUID().uuidString)
            root = dir
            source = dir.appendingPathComponent("Volume/PasteMemo.app")
            update = UpdateTransaction(installed: dir.appendingPathComponent("Apps/PasteMemo.app"),
                                       version: "2.0.0-beta.1", background: background)
            for (app, version) in [(update.installed, "1.0.0"), (source, update.version)] {
                for path in ["MacOS", "Resources/PasteMemo_PasteMemo.bundle", "_CodeSignature"] {
                    try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/" + path),
                                                            withIntermediateDirectories: true)
                }
                let info = ["CFBundleIdentifier": "com.example.test", "CFBundleExecutable": "PasteMemo",
                            "CFBundleShortVersionString": version]
                let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                try data.write(to: app.appendingPathComponent("Contents/Info.plist"))
                for path in ["MacOS/PasteMemo", "MacOS/pastememo-update",
                             "Resources/PasteMemo_PasteMemo.bundle/content", "_CodeSignature/CodeResources"] {
                    let file = app.appendingPathComponent("Contents/" + path)
                    try Data(version.utf8).write(to: file)
                    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
                }
            }
            try Data("old-only".utf8).write(to: update.installed.appendingPathComponent("legacy.bundle"))
            original = try update.identity(update.installed)
        }

        func stage() throws -> UInt64 {
            try update.stage(from: source) { _ in }
            return try update.identity(update.slot)
        }

        func check(_ app: URL, old: Bool) throws {
            let version = old ? "1.0.0" : update.version
            #expect(try UpdateTransaction.info(app)["CFBundleShortVersionString"] as? String == version)
            for path in ["MacOS/PasteMemo", "MacOS/pastememo-update",
                         "Resources/PasteMemo_PasteMemo.bundle/content", "_CodeSignature/CodeResources"] {
                let bytes = try Data(contentsOf: app.appendingPathComponent("Contents/" + path))
                #expect(bytes == Data(version.utf8))
            }
            #expect(FileManager.default.fileExists(atPath: app.appendingPathComponent("legacy.bundle").path) == old)
            #expect((try update.identity(app) == original) == old)
        }

        func clean() {
            do { try FileManager.default.removeItem(at: root) }
            catch { Issue.record("Temporary application cleanup failed: \\(error)") }
        }
    }

    @Test(arguments: [false, true])
    func copyInterruptedBeforeQuit(background: Bool) throws {
        let f = try Fixture(background: background)
        defer { f.clean() }
        #expect(throws: POSIXError.self) {
            try f.update.stage(from: f.source, copy: { _, slot in
                try FileManager.default.createDirectory(at: slot, withIntermediateDirectories: true)
                try Data([1]).write(to: slot.appendingPathComponent("partial"))
                throw POSIXError(.ENOSPC)
            }, validate: { _ in Issue.record("Cannot validate a partial copy") })
        }
        try f.check(f.update.installed, old: true)
        #expect(!FileManager.default.fileExists(atPath: f.update.directory.path))
    }

    @Test(arguments: [false, true])
    func restoredVersionConsumesFailureOnceAndBlocksOnlyThatRetry(automatic: Bool) throws {
        let suite = "UpdateTest-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let checker = UpdateChecker.shared
        let previous = checker.lastIssue
        defer {
            checker.lastIssue = previous
            defaults.removePersistentDomain(forName: suite)
        }
        let version = "99.0.0-beta.1"
        defaults.set(version, forKey: automatic ? "autoInstalledVersion" : "manualInstallVersion")
        defaults.set(UUID().uuidString, forKey: "pendingUpdateJob")
        defaults.set("notes", forKey: "autoInstalledNotes")
        checker.lastIssue = nil
        checker.announceAutoInstallIfNeeded(defaults: defaults)
        #expect(checker.lastIssue == .installFailed)
        #expect(!UpdateChecker.canRetryAutomatically(version, defaults: defaults))
        #expect(UpdateChecker.canRetryAutomatically("99.0.0-beta.2", defaults: defaults))
        for key in ["autoInstalledVersion", "manualInstallVersion", "pendingUpdateJob", "autoInstalledNotes"] {
            #expect(defaults.object(forKey: key) == nil)
        }
        checker.lastIssue = nil
        checker.announceAutoInstallIfNeeded(defaults: defaults)
        #expect(checker.lastIssue == nil)
    }

    @Test func rechecksIdleAndPreferencesBeforeCommitting() throws {
        for background in [true, false] {
            for enabled in [true, false] {
                for idle in [true, false] {
                    let pipe = Pipe()
                    let handoff = UpdateTransaction.Handoff(input: pipe.fileHandleForWriting)
                    let commit = UpdateChecker.shouldCommit(background: background, enabled: enabled, idle: idle)
                    try handoff.decide(install: commit)
                    let decision = pipe.fileHandleForReading.readDataToEndOfFile()
                    #expect(decision == (background && (!idle || !enabled) ? Data() : Data([1])))
                }
            }
        }
    }

    @Test func legacyResourcesAndNoMCPReachSignatureCheck() throws {
        let f = try Fixture(background: false)
        defer { f.clean() }
        let name = "PasteMemo_PasteMemo.bundle"
        try FileManager.default.moveItem(at: f.source.appendingPathComponent("Contents/Resources/" + name),
                                         to: f.source.appendingPathComponent(name))
        try FileManager.default.removeItem(at: f.source.appendingPathComponent("Contents/MacOS/pastememo-update"))
        #expect(throws: UpdateTransaction.Failure.invalidSignature) { try f.update.prepare(from: f.source) }
        try f.check(f.update.installed, old: true)
    }

    @Test func missingHelperAbortsBeforeQuit() throws {
        let f = try Fixture(background: false)
        defer { f.clean() }
        _ = try f.stage()
        try f.update.checkExchangeSupport()
        let helper = f.update.installed.appendingPathComponent("Contents/MacOS/pastememo-update")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: helper.path)
        #expect(throws: (any Error).self) { try f.update.startHelper() }
        try f.check(f.update.installed, old: true)
        #expect(!FileManager.default.fileExists(atPath: f.update.directory.path))
    }

    @Test func invalidDiskImageLeavesOriginalIntact() throws {
        let f = try Fixture(background: true)
        defer { f.clean() }
        let dmg = f.root.appendingPathComponent("invalid.dmg")
        try Data("bad".utf8).write(to: dmg)
        #expect(throws: UpdateTransaction.Failure.wrongPackage) { try f.update.prepare(diskImage: dmg) }
        try f.check(f.update.installed, old: true)
        #expect(!FileManager.default.fileExists(atPath: f.update.directory.path))
    }

    @Test func badPackageNeverChangesInstalledCopy() throws {
        let f = try Fixture(background: false)
        defer { f.clean() }
        #expect(throws: UpdateTransaction.Failure.invalidSignature) { try f.update.prepare(from: f.source) }
        for key in ["CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleExecutable"] {
            var info = try UpdateTransaction.info(f.source)
            let url = f.source.appendingPathComponent("Contents/Info.plist")
            let saved = try Data(contentsOf: url)
            info[key] = "wrong"
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url)
            #expect(throws: UpdateTransaction.Failure.wrongPackage) { try f.update.prepare(from: f.source) }
            try saved.write(to: url)
        }
        try FileManager.default.removeItem(at: f.source.appendingPathComponent("Contents/Resources"))
        #expect(throws: UpdateTransaction.Failure.wrongPackage) { try f.update.prepare(from: f.source) }
        #expect(throws: (any Error).self) { try f.update.prepare(from: f.root.appendingPathComponent("missing")) }
        try f.check(f.update.installed, old: true)
        #expect(!FileManager.default.fileExists(atPath: f.update.directory.path))
    }

    @Test(arguments: [false, true])
    func atomicInstallAndLaunchRollback(background: Bool) async throws {
        for success in [false, true] {
            let f = try Fixture(background: background)
            defer { f.clean() }
            let staged = try f.stage()
            var attempts = 0
            let result = await f.update.finish(original: f.original, candidate: staged) { app, quiet in
                #expect(quiet == background)
                #expect(app == f.update.installed)
                attempts += 1
                do {
                    try f.check(app, old: attempts == 2)
                    if attempts == 1 { try f.check(f.update.slot, old: true) }
                } catch { Issue.record(error) }
                return success || attempts == 2 ? .ready : .failed
            }
            #expect(result == (success ? .installed : .restored))
            #expect(attempts == (success ? 1 : 2))
            try f.check(f.update.installed, old: !success)
            #expect(!FileManager.default.fileExists(atPath: f.update.directory.path))
        }
    }

    @Test func deniedExchangeRelaunchesOriginalOnly() async throws {
        let f = try Fixture(background: true)
        defer { f.clean() }
        let staged = try f.stage()
        let result = await f.update.finish(original: f.original, candidate: staged,
                                           swap: { _, _ in throw POSIXError(.EACCES) }) { app, quiet in
            #expect(quiet)
            #expect((try? f.update.identity(app)) == f.original)
            return .ready
        }
        #expect(result == .restored)
        try f.check(f.update.installed, old: true)
        #expect(!FileManager.default.fileExists(atPath: f.update.directory.path))
    }

    @Test func failedRollbackOrSlowLaunchPreservesBackup() async throws {
        for slow in [false, true] {
            let f = try Fixture(background: false)
            defer { f.clean() }
            let staged = try f.stage()
            var swaps = 0
            let result = await f.update.finish(original: f.original, candidate: staged, swap: { a, b in
                swaps += 1
                if swaps > 1 { throw POSIXError(.EIO) }
                try UpdateTransaction.exchange(a, b)
            }, launch: { _, _ in slow ? .unconfirmed : .failed })
            #expect(result == (slow ? .retainedBackup : .recoveryNeeded))
            #expect(swaps == (slow ? 1 : 2))
            if !slow {
                var shown: URL?
                var reopened: URL?
                await f.update.recover(original: f.original, candidate: staged, reveal: { shown = $0 }) { url, quiet in
                    #expect(!quiet)
                    reopened = url
                }
                #expect(shown == f.update.slot)
                #expect(reopened == f.update.slot)
            }
            try f.check(f.update.slot, old: true)
            try f.check(f.update.installed, old: false)
        }
    }

    @Test(arguments: [false, true]) func externalReplacementIsNotOverwritten(ready: Bool) async throws {
        let f = try Fixture(background: false)
        defer { f.clean() }
        let staged = try f.stage()
        let other = f.root.appendingPathComponent("external")
        let result = await f.update.finish(original: f.original, candidate: staged) { app, _ in
            do {
                try FileManager.default.moveItem(at: app, to: other)
                try FileManager.default.copyItem(at: other, to: app)
            } catch { Issue.record(error) }
            return ready ? .ready : .failed
        }
        #expect(result == .recoveryNeeded)
        await f.update.recover(original: f.original, candidate: staged, reveal: { url in
            #expect(url == f.update.slot)
        }, reopen: { _, _ in Issue.record("Unexpected concurrent launch") })
        try f.check(f.update.slot, old: true)
        try f.check(f.update.installed, old: false)
    }

    @Test func rejectedAfterReadyKeepsOriginal() async throws {
        let f = try Fixture(background: true)
        defer { f.clean() }
        let staged = try f.stage()
        let profile = "Contents/embedded.provisionprofile"
        try Data("profile".utf8).write(to: f.update.slot.appendingPathComponent(profile))
        let result = await f.update.finish(original: f.original, candidate: staged, beforeInstall: {
            throw UpdateTransaction.Failure.invalidSignature
        }) { url, _ in
            #expect(url == f.update.installed)
            return .ready
        }
        #expect(result == .restored)
        try f.check(f.update.installed, old: true)
    }

    @Test func stagePreservesProvisioningProfile() throws {
        let f = try Fixture(background: false)
        defer { f.clean() }
        let profile = "Contents/embedded.provisionprofile"
        try Data("profile".utf8).write(to: f.source.appendingPathComponent(profile))
        _ = try f.stage()
        #expect(try Data(contentsOf: f.update.slot.appendingPathComponent(profile)) == Data("profile".utf8))
    }
}
