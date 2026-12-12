import Foundation
import Testing
@testable import PasteMemo

/// Terminals get full paths when files are pasted — a built-in list the user can add to and
/// remove from in Settings.
@Suite("Terminal apps")
@MainActor
struct TerminalAppsTests {
    private func withDefaults(_ body: (UserDefaults) throws -> Void) rethrows {
        let suite = "TerminalAppsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }

    @Test("a removed built-in stops counting, adding it back restores it")
    func removeBuiltIn() {
        withDefaults { defaults in
            let apps = TerminalApps(defaults: defaults)
            #expect(apps.contains("com.muxy-beta.app"))
            #expect(apps.contains("io.appmakes.otty"))

            apps.remove(bundleID: "com.muxy-beta.app")
            #expect(!apps.contains("com.muxy-beta.app"))
            #expect(!TerminalApps(defaults: defaults).contains("com.muxy-beta.app"))

            apps.add(bundleID: "com.muxy-beta.app", name: "Muxy Beta")
            #expect(apps.contains("com.muxy-beta.app"))
            #expect(apps.added.isEmpty && apps.removed.isEmpty)
        }
    }

    @Test("an added app counts and survives a relaunch until removed")
    func addCustom() {
        withDefaults { defaults in
            let apps = TerminalApps(defaults: defaults)
            #expect(!apps.contains("com.microsoft.VSCode"))

            apps.add(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code")
            #expect(TerminalApps(defaults: defaults).contains("com.microsoft.VSCode"))

            apps.remove(bundleID: "com.microsoft.VSCode")
            #expect(!TerminalApps(defaults: defaults).contains("com.microsoft.VSCode"))
            #expect(apps.removed.isEmpty)
        }
    }

    @Test("settings list installed built-ins and every added app, removed ones left out")
    func listed() {
        let installed = ["a.term": "Alpha", "b.term": "Beta", "c.custom": "Gamma Now"]
        let apps = TerminalApps.listed(
            builtIn: ["a.term", "b.term", "z.notInstalled"],
            added: ["c.custom": "Gamma", "d.gone": "Delta"],
            removed: ["b.term"],
            installedName: { installed[$0] }
        )
        #expect(apps.map(\.bundleID) == ["a.term", "d.gone", "c.custom"])
        #expect(apps.map(\.name) == ["Alpha", "Delta", "Gamma Now"])
    }
}
