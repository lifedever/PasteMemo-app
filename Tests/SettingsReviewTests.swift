import AppKit
import SwiftUI
import Testing
@testable import PasteMemo

@MainActor
struct SettingsReviewTests {
    private func window() -> CallbackWindow {
        _ = NSApplication.shared
        let w = CallbackWindow(contentRect: NSRect(origin: .zero, size: SettingsRoot.defaultSize),
                               styleMask: SettingsRoot.windowStyle, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        SettingsRoot.configure(w)
        return w
    }

    @Test func minimumAndSavedSize() {
        let name = UUID().uuidString
        defer { NSWindow.removeFrame(usingName: name) }
        let original = window()
        original.minSize = .zero
        original.setFrame(NSRect(x: 150, y: 200, width: 371, height: 240), display: false)
        original.saveFrame(usingName: name)
        let w = window()
        w.restoreUserFrame(named: name)
        let minimum = NSSize(width: 480, height: 420)
        #expect(w.minSize == minimum)
        #expect(w.frame.size == minimum)
        #expect(SettingsRoot.initialSize(in: NSSize(width: 540, height: 510)) == minimum)
        #expect(SettingsLayout(width: minimum.width, height: minimum.height).collapsed)
    }

    @Test func moveWithoutResizing() {
        let name = UUID().uuidString
        defer { NSWindow.removeFrame(usingName: name) }
        let w = window()
        w.restoreUserFrame(named: name)
        #expect(UserDefaults.standard.string(forKey: "NSWindow Frame " + name) == nil)
        let target = w.frame.origin.applying(CGAffineTransform(translationX: 24, y: 17))
        w.delegate?.windowWillMove?(Notification(name: NSWindow.willMoveNotification, object: w))
        w.setFrameOrigin(target)
        w.delegate?.windowDidMove?(Notification(name: NSWindow.didMoveNotification, object: w))
        let restored = window()
        restored.restoreUserFrame(named: name)
        #expect(restored.frame.origin == target)
        #expect(restored.frame.size == w.frame.size)
    }

    @Test func localizedSearchAliases() {
        #expect(SettingsCategory.aiService.matches(L10n.tr("settings.aiService.temperature")))
        #expect(SettingsCategory.aiService.matches(L10n.tr("settings.aiService.cli.extraArgs")))
        #expect(SettingsCategory.data.matches("webDAV"))
        #expect(SettingsCategory.data.matches(L10n.tr("settings.search.sync")))
        #expect(SettingsCategory.quickPanel.matches(L10n.tr("settings.addNewLine")))
        #expect(!SettingsCategory.general.matches("webDAV"))
    }

    @Test func editingTextOwnsCommandKeys() throws {
        let w = window()
        let model = SettingsNavigationModel()
        model.select(.aiService)
        model.select(.shortcuts)
        model.goBack()
        w.contentViewController = SettingsRoot.controller(size: SettingsRoot.defaultSize,
            rootView: SettingsRoot().environmentObject(model))
        w.alphaValue = 0
        w.setFrameOrigin(CGPoint(x: -12000, y: -12000))
        w.makeKeyAndOrderFront(nil)
        defer { w.contentViewController = nil; w.close() }
        let field = NSTextField(frame: NSRect(x: 4, y: 4, width: 140, height: 20))
        w.contentView?.addSubview(field)
        w.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        for (ch,code) in [("[",33),("]",30),("f",3)] {
            field.selectText(nil)
            try #require(w.firstResponder is NSTextView)
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: ch,
                charactersIgnoringModifiers: ch, isARepeat: false, keyCode: UInt16(code)))
            _ = w.performKeyEquivalent(with: event)
            #expect(model.selection == .aiService)
            #expect(!model.editingSearch)
            if model.selection != .aiService { model.goForward() }
        }
    }

    @Test func allInputFieldsHaveExplicitLabels() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Views/Settings")
        let files = try #require(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
        var count = 0
        for case let url as URL in files where url.pathExtension == "swift" {
            let source = try String(contentsOf: url, encoding: .utf8)
            for match in source.matches(of: /(?:TextField|SecureField|TextEditor)\(/) {
                count += 1
                let field = source[match.range.lowerBound...].split(separator: "\n")
                let modifiers = field.dropFirst().prefix { line in
                    let line = line.trimmingCharacters(in: .whitespaces)
                    return line.hasPrefix(".") || line.hasPrefix("prompt:")
                }
                let labeled = ([field[0]] + modifiers).joined().contains(".accessibilityLabel(")
                #expect(labeled, "\(url.lastPathComponent) \(field[0])")
            }
        }
        #expect(count >= 19)
    }

    @Test func storageSelectionTracksAccent() throws {
        _ = NSApplication.shared
        func bitmap(_ accent: SettingsAccent) throws -> Data {
            let v = StorageCheckmark(isOn: true, action: {})
                .environment(\.studioAccent, accent).frame(width: 36, height: 36)
            let host = NSHostingView(rootView: v)
            host.frame = NSRect(x: 0, y: 0, width: 36, height: 36)
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            return try #require(rep.representation(using: .png, properties: [:]))
        }
        let a = try bitmap(.orange)
        let b = try bitmap(.teal)
        #expect(a != b)
    }

    @Test func accentRingsFitInsideClippedRow() throws {
        _ = NSApplication.shared
        for width in [480.0, 974.0] {
            let layout = SettingsLayout(width: width)
            for choice in [SettingsAccent.orange, .nativeClear] {
                let picker = SettingsAccentPicker(accent: .constant(choice))
                    .environment(\.settingsLayout, layout)
                    .environment(\.colorScheme, .light)
                    .padding(.vertical, 10).clipped().background(Color.white)
                let host = NSHostingView(rootView: picker)
                host.appearance = NSAppearance(named: .aqua)
                host.frame.size = host.fittingSize
                host.layoutSubtreeIfNeeded()
                let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                let scale = CGFloat(rep.pixelsWide) / host.bounds.width
                let edge = choice == .orange ? 0 : rep.pixelsWide - 1
                let step = choice == .orange ? 1 : -1
                let y = rep.pixelsHigh / 2
                let margin = try #require(rep.colorAt(x: edge, y: y)?.usingColorSpace(.sRGB))
                #expect(margin.greenComponent > 0.97)
                let ring = try #require(rep.colorAt(x: edge + step * Int(3 * scale), y: y)?.usingColorSpace(.sRGB))
                #expect(ring.greenComponent < 0.65)
            }
        }
    }

    @Test func packagedArtBudget() throws {
        let names = Set(SettingsArtwork.allCases.map(\.rawValue))
        #expect(names == ["memo", "photo", "clip", "vista", "desktop", "desktop-dark"])
        let url = try #require(SettingsArtwork.vista.url)
        let image = try #require(NSImage(contentsOf: url))
        let rep = try #require(image.representations.first)
        #expect((400...480).contains(rep.pixelsWide))
        #expect((235...265).contains(rep.pixelsHigh))
    }

    @Test func introTranslations() throws {
        let base = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/Localization")
        for lang in L10n.supportedLanguages {
            let url = base.appendingPathComponent(lang.code + ".lproj/Localizable.strings")
            let strings = try #require(NSDictionary(contentsOf: url) as? [String:String])
            if lang.code.hasPrefix("zh") { #expect(strings["settings.accent.orange"] == "柑橘橙") }
            if lang.code == "zh-Hans" {
                #expect(strings["appearanceIntro.detail"] == "选一个喜欢的配色，再挑一种顺手的快捷面板布局。")
                #expect(strings["appearanceIntro.chooseColor"] == "选择配色")
                #expect(strings["appearanceIntro.chooseLayout"] == "选择快捷面板布局")
            }
            let keys = ["appearanceIntro.title","appearanceIntro.detail","appearanceIntro.recommended",
                        "appearanceIntro.chooseColor","appearanceIntro.chooseLayout",
                        "appearanceIntro.confirm","appearanceIntro.later","appearanceIntro.hint","appearanceIntro.new","appearanceIntro.reopen","settings.search.sync",
                        "settings.accent.nativeClear"]
            let missing = keys.filter { (strings[$0] ?? "").isEmpty }
            #expect(missing.isEmpty, "\(lang.code) \(missing)")
        }
    }
}
