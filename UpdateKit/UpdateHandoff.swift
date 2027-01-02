import AppKit

extension UpdateTransaction {
    /// The child must receive an explicit commit. Closing the pipe, including
    /// when the parent crashes or the user resumes work, cancels the update.
    package struct Handoff: Sendable {
        let input: FileHandle

        package func decide(install: Bool) throws {
            defer { try? input.close() }
            if install { try input.write(contentsOf: Data([1])) }
        }
    }

    package func startHelper() throws -> Handoff {
        let helper = Process()
        helper.executableURL = installed.appendingPathComponent("Contents/MacOS/pastememo-update")
        helper.arguments = [id.uuidString, version, background ? "background" : "manual"]
        let ready = Pipe()
        let decision = Pipe()
        helper.standardOutput = ready
        helper.standardInput = decision
        do {
            try helper.run()
            let reader = ready.fileHandleForReading
            var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 30_000) > 0, try reader.read(upToCount: 1) == Data([1]) else {
                throw Failure.helperUnavailable
            }
            return Handoff(input: decision.fileHandleForWriting)
        } catch {
            if helper.isRunning { helper.terminate() }
            discardSlot()
            throw Failure.helperUnavailable
        }
    }

    func checkExchangeSupport() throws {
        let a = directory.appendingPathComponent("probe-a")
        let b = directory.appendingPathComponent("probe-b")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: false)
        try Self.exchange(a, b)
        try FileManager.default.removeItem(at: a)
        try FileManager.default.removeItem(at: b)
    }

    @MainActor
    package static func runHelper(arguments: [String]) async throws {
        let parent = getppid()
        guard arguments.count == 4, let id = UUID(uuidString: arguments[1]),
              let application = NSRunningApplication(processIdentifier: parent),
              let path = application.bundleURL,
              application.executableURL?.lastPathComponent == "PasteMemo",
              Bundle.main.executableURL?.resolvingSymlinksInPath().path ==
                path.appendingPathComponent("Contents/MacOS/pastememo-update").resolvingSymlinksInPath().path
        else { throw Failure.invalidParent }

        let job = UpdateTransaction(installed: path, version: arguments[2],
                                    background: arguments[3] == "background", id: id)
        let original = try job.identity(path)
        let candidate = try job.identity(job.slot)
        try job.validate(job.slot)
        try job.checkExchangeSupport()
        try FileHandle.standardOutput.write(contentsOf: Data([1]))
        guard try FileHandle.standardInput.read(upToCount: 1) == Data([1]) else {
            job.discardSlot()
            return
        }
        while getppid() == parent {
            try await Task.sleep(for: .milliseconds(100))
        }
        let result = await job.finish(original: original, candidate: candidate, beforeInstall: {
            // The user may have spent time in the quit flow after the ready signal.
            try job.validate(job.slot)
        }) { url, background in
            let replacing = (try? job.identity(url)) == candidate
            return await launch(url, background: background, confirmation: replacing ? job : nil)
        }
        if result == .recoveryNeeded {
            await job.recover(original: original, candidate: candidate, reveal: {
                NSWorkspace.shared.activateFileViewerSelecting([$0])
            }, reopen: { url, quiet in
                _ = await launch(url, background: quiet)
            })
        }
        NSLog("UPDATE %@ finished: %@ (%@)", job.version, String(describing: result), job.directory.path)
    }

    @MainActor
    func recover(original: UInt64, candidate: UInt64,
                 reveal: (URL) -> Void, reopen: (URL, Bool) async -> Void) async {
        let current = try? identity(installed)
        if (try? identity(slot)) == original {
            reveal(slot)
            // A different installation may already be running at this path.
            if current == candidate { await reopen(slot, background) }
        } else if current == original {
            // The swap back succeeded but Launch Services could not open it.
            reveal(installed)
        } else {
            reveal(installed.deletingLastPathComponent())
        }
    }

    private static let launchKey = "PASTEMEMO_UPDATE_JOB"
    private static let receiptKey = "PASTEMEMO_UPDATE_USER_RECEIPT"

    // The candidate can have a different Team ID and no permission to write
    // beside the installed app. Only the helper creates the private job folder.
    struct LaunchReceipt: Sendable {
        let folder: URL
        let legacy: URL
        var file: URL { folder.appendingPathComponent("ready") }

        init(_ transaction: UpdateTransaction, cache: URL = .cachesDirectory) {
            folder = cache.appendingPathComponent("com.lifedever.pastememo.update-" + transaction.id.uuidString)
            legacy = transaction.directory.appendingPathComponent("ready")
        }

        func prepare() throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                    attributes: [.posixPermissions: 0o700])
        }

        func write(pid: pid_t, userReceipt: Bool) throws {
            try Data(String(pid).utf8).write(to: userReceipt ? file : legacy, options: .withoutOverwriting)
        }

        func matches(pid: pid_t) -> Bool {
            let expected = Data(String(pid).utf8)
            // Old clients only know about the installation-side receipt.
            if let current = try? Data(contentsOf: file) { return current == expected }
            return (try? Data(contentsOf: legacy)) == expected
        }

        func clean() {
            if unlink(file.path) != 0 && errno != ENOENT { NSLog("UPDATE receipt cleanup failed: %d", errno) }
            if rmdir(folder.path) != 0 && errno != ENOENT { NSLog("UPDATE receipt folder cleanup failed: %d", errno) }
        }
    }

    /// Called by the newly launched client after its store, actions and panel
    /// are initialized, not merely when Launch Services has allocated a PID.
    package static func confirmLaunch() {
        guard let value = ProcessInfo.processInfo.environment[launchKey],
              let id = UUID(uuidString: value) else { return }
        let job = UpdateTransaction(installed: Bundle.main.bundleURL, version: "", background: false, id: id)
        let userReceipt = ProcessInfo.processInfo.environment[receiptKey] == "1"
        // Legacy helpers still require their sibling file. Never block the UI
        // on consent for writing to a removable volume.
        DispatchQueue.global(qos: .userInitiated).async {
            do { try LaunchReceipt(job).write(pid: getpid(), userReceipt: userReceipt) }
            catch { NSLog("UPDATE startup confirmation failed: %@", String(describing: error)) }
        }
    }

    @MainActor
    private final class OpenRequest {
        var result: Swift.Result<NSRunningApplication, Error>?
    }

    // NSRunningApplication can retain a stale isTerminated value in a
    // command-line helper. ESRCH confirms exit even without an AppKit event loop.
    private static func exited(_ app: NSRunningApplication) -> Bool {
        let pid = app.processIdentifier
        return app.isTerminated || (pid > 0 && kill(pid, 0) == -1 && errno == ESRCH)
    }

    @MainActor
    static func launch(_ url: URL, background: Bool, confirmation: UpdateTransaction? = nil) async -> Launch {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !background
        configuration.promptsUserIfNeeded = false
        let receipt = confirmation.map { LaunchReceipt($0) }
        if let confirmation, let receipt {
            do { try receipt.prepare() }
            catch {
                NSLog("UPDATE receipt setup failed: %@", String(describing: error))
                return .failed
            }
            configuration.environment = [launchKey: confirmation.id.uuidString, receiptKey: "1"]
        }
        defer { receipt?.clean() }
        let request = OpenRequest()
        let deadline = ContinuousClock.now + .seconds(60)
        Task {
            do { request.result = .success(try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)) }
            catch { request.result = .failure(error) }
        }
        do {
            while ContinuousClock.now < deadline {
                if let app = try request.result?.get() {
                    guard app.bundleURL?.standardizedFileURL == url.standardizedFileURL else { return .unconfirmed }
                    if exited(app) { return .failed }
                    if app.isFinishedLaunching {
                        guard let receipt else { return .ready }
                        if receipt.matches(pid: app.processIdentifier) {
                            return exited(app) ? .failed : .ready
                        }
                    }
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            // An outstanding OS launch request may still complete. Never swap
            // underneath it, or delete the backup of an unconfirmed client.
            return .unconfirmed
        } catch {
            NSLog("UPDATE launch failed: %@", String(describing: error))
            return NSWorkspace.shared.runningApplications.contains { $0.bundleURL == url && !exited($0) } ? .unconfirmed : .failed
        }
    }
}
