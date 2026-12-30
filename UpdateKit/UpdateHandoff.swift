import AppKit

extension UpdateTransaction {
    // The already signed command-line executable in Contents/MacOS can wait
    // for the main process without a second GUI instance or a shell script.
    package static let helperArgument = "--finish-pastememo-update"

    package func startHelper() throws {
        let helper = Process()
        helper.executableURL = installed.appendingPathComponent("Contents/MacOS/pastememo-mcp")
        helper.arguments = [Self.helperArgument, id.uuidString, version, background ? "background" : "manual"]
        let ready = Pipe()
        helper.standardOutput = ready
        helper.standardInput = FileHandle.nullDevice
        do {
            try helper.run()
            let reader = ready.fileHandleForReading
            var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 30_000) > 0, try reader.read(upToCount: 1) == Data([1]) else {
                if helper.isRunning { helper.terminate() }
                throw Failure.helperUnavailable
            }
        } catch {
            discardSlot()
            throw error
        }
    }

    // The helper can have different volume access from the main process.
    // Exercise the same operation before telling the running app to quit.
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
        guard arguments.count == 5, let id = UUID(uuidString: arguments[2]),
              let application = NSRunningApplication(processIdentifier: parent),
              let path = application.bundleURL,
              application.executableURL?.lastPathComponent == "PasteMemo",
              Bundle.main.executableURL?.resolvingSymlinksInPath().path ==
                path.appendingPathComponent("Contents/MacOS/pastememo-mcp").resolvingSymlinksInPath().path
        else { throw Failure.invalidParent }

        let job = UpdateTransaction(installed: path, version: arguments[3],
                                    background: arguments[4] == "background", id: id)
        let original = try job.identity(path)
        let candidate = try job.identity(job.slot)
        try job.validate(job.slot)
        try job.checkExchangeSupport()
        try FileHandle.standardOutput.write(contentsOf: Data([1]))
        // Wait for applicationWillTerminate (including relay queue persistence).
        while getppid() == parent {
            try await Task.sleep(for: .milliseconds(100))
        }
        let result = await job.finish(original: original, candidate: candidate, launch: launch)
        NSLog("UPDATE %@ finished: %@ (%@)", job.version, String(describing: result), job.directory.path)
    }

    @MainActor
    static func launch(_ url: URL, background: Bool) async -> Launch {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = !background
        configuration.promptsUserIfNeeded = false
        do {
            let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            guard app.bundleURL?.standardizedFileURL == url.standardizedFileURL else { return .unconfirmed }
            let deadline = ContinuousClock.now + .seconds(60)
            while !app.isTerminated && !app.isFinishedLaunching && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(250))
            }
            if app.isTerminated { return .failed }
            guard app.isFinishedLaunching else { return .unconfirmed }
            try await Task.sleep(for: .seconds(3))
            return app.isTerminated ? .failed : .ready
        } catch {
            NSLog("UPDATE launch failed: %@", String(describing: error))
            return NSWorkspace.shared.runningApplications.contains { $0.bundleURL == url } ? .unconfirmed : .failed
        }
    }
}
