import AppKit
import Observation

private let ADDED_KEY = "terminalAppsAdded"
private let REMOVED_KEY = "terminalAppsRemoved"

/// Apps treated as terminals when pasting: files and images go in as full paths, rich text as
/// plain text. A built-in list plus the user's own changes (Settings → General → Terminals) —
/// new terminals keep appearing, and one missing from the list gets bare filenames, which
/// Claude Code can't turn back into images (Muxy pastes the pasteboard's text over its file URLs).
@Observable
@MainActor
final class TerminalApps {
    static let shared = TerminalApps()

    /// IDs checked against each app's Homebrew cask (uninstall / zap) or its own build config.
    nonisolated static let builtIn: Set<String> = [
        // Terminal emulators
        "com.apple.Terminal",
        "com.googlecode.iterm2",            // iTerm2
        "com.mitchellh.ghostty",            // Ghostty
        "dev.warp.Warp-Stable",             // Warp
        "dev.warp.Warp-Preview",            // Warp Preview
        "org.alacritty",                    // Alacritty
        "net.kovidgoyal.kitty",             // kitty
        "co.zeit.hyper",                    // Hyper
        "com.github.wez.wezterm",           // WezTerm
        "com.raphaelamorim.rio",            // Rio
        "com.raphaelamorim.canario",        // Canario
        "org.tabby",                        // Tabby
        "dev.commandline.waveterm",         // Wave Terminal
        "org.contourterminal.Contour",      // Contour
        "com.yourcompany.cool-retro-term",  // Cool Retro Term
        "dev.archipelago",                  // Archipelago
        // Terminals built around coding agents
        "com.muxy.app",                     // Muxy
        "com.muxy-beta.app",                // Muxy Beta
        "io.appmakes.otty",                 // Otty
        "com.cmuxterm.app",                 // cmux
        "fun.tw93.kaku",                    // Kaku
        "sh.kero",                          // Kero
        "com.calyx.terminal",               // Calyx
        "be.zenjoy.zentty",                 // Zentty
        "dev.herdr.app",                    // Herdr
        "com.dirijor.diri",                 // diri
        "com.supaterm.desktop",             // Supaterm
        "app.supabit.supacode",             // supacode
        "io.vlinx.vlxterm.release",         // VelaTerm
        "com.superlogical.rex",             // Rex
        "com.nodeterm.app",                 // nodeterm
        // SSH clients
        "com.termius-dmg.mac",              // Termius
        "com.termius-beta.mac",             // Termius Beta
        "org.electerm.electerm",            // electerm
        "KingToolbox.WindTerm",             // WindTerm
        "com.emtec.zoc9",                   // ZOC
        "app.termora",                      // Termora
        "com.oxideterm.app",                // OxideTerm
        "com.kkterm.app",                   // KKTerm
        "com.netsarang.portx",              // portx
        "com.netsarang.xcasca",             // Xcasca
    ]

    /// Apps the user added, by bundle ID → name (the name shows even once the app is gone).
    private(set) var added: [String: String]
    /// Built-in IDs the user removed.
    private(set) var removed: Set<String>

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        added = defaults.dictionary(forKey: ADDED_KEY) as? [String: String] ?? [:]
        removed = Set(defaults.stringArray(forKey: REMOVED_KEY) ?? [])
    }

    func contains(_ bundleID: String) -> Bool {
        added[bundleID] != nil || (Self.builtIn.contains(bundleID) && !removed.contains(bundleID))
    }

    /// Adding a removed built-in just brings it back.
    func add(bundleID: String, name: String) {
        if Self.builtIn.contains(bundleID) {
            removed.remove(bundleID)
        } else {
            added[bundleID] = name
        }
        save()
    }

    func remove(bundleID: String) {
        added.removeValue(forKey: bundleID)
        if Self.builtIn.contains(bundleID) { removed.insert(bundleID) }
        save()
    }

    /// What Settings lists: the built-ins installed on this Mac, plus everything the user added.
    func listedApps() -> [(bundleID: String, name: String)] {
        Self.listed(builtIn: Self.builtIn, added: added, removed: removed, installedName: Self.installedName)
    }

    /// `installedName` returns nil for an app that isn't installed.
    nonisolated static func listed(
        builtIn: Set<String>, added: [String: String], removed: Set<String>,
        installedName: (String) -> String?
    ) -> [(bundleID: String, name: String)] {
        var apps: [String: String] = [:]
        for id in builtIn where !removed.contains(id) {
            if let name = installedName(id) { apps[id] = name }
        }
        for (id, name) in added {
            apps[id] = installedName(id) ?? name
        }
        return apps.map { (bundleID: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func installedName(_ bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        return FileManager.default.displayName(atPath: url.path)
            .replacingOccurrences(of: ".app", with: "", options: [.anchored, .backwards])
    }

    private func save() {
        defaults.set(added, forKey: ADDED_KEY)
        defaults.set(Array(removed).sorted(), forKey: REMOVED_KEY)
    }
}
