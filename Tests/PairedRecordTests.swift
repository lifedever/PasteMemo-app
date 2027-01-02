import Foundation
import Testing
@testable import PasteMemo

struct PairedRecordTests {
    let now = Date(timeIntervalSince1970: 1700000000)
    let pair = UUID()
    var clip: PairedClip { PairedClip(id: UUID(), pair: pair, created: now, text: "Meet at the park") }

    @Test func directionsScopesAndPrivacy() {
        let group = UUID()
        for direction in PairPreferences.Direction.allCases {
            for scope in PairPreferences.Scope.allCases {
                var prefs = PairPreferences(id: pair, name: "Mac", direction: direction, scope: scope)
                var row = clip
                row.group = group
                row.pinned = true
                prefs.groups.insert(group)
                #expect(prefs.allows(row, to: .phone, explicit: true, now: now) == [.both, .toPhone].contains(direction))
                #expect(prefs.allows(row, to: .mac, explicit: true, now: now) == [.both, .toMac].contains(direction))
                let mismatched = PairPreferences(id: UUID(), name: prefs.name, direction: direction, scope: scope)
                #expect(!mismatched.allows(row, to: .phone, explicit: true, now: now))
                row.text = "验证码 830924"
                #expect(!prefs.allows(row, to: .phone, explicit: true, now: now))
            }
        }
    }
    @Test func exclusionsAndDestination() {
        var p = PairPreferences(id: pair, name: "Mac", direction: .both)
        #expect(!p.allows(clip, to: .phone, explicit: true, now: now))
        p.scope = .recent
        #expect(!p.allows(clip, to: .phone, explicit: true, now: now.addingTimeInterval(8 * 86400)))
        p.scope = .manual
        #expect(!p.allows(clip, to: .phone, explicit: false, now: now))
        p.scope = .groups
        #expect(!p.allows(clip, to: .phone, explicit: true, now: now))
        #expect(PairPreferences.target(explicit: nil, preferred: pair, pairs: [p]) == pair)
        #expect(PairPreferences.target(explicit: UUID(), preferred: pair, pairs: [p]) == nil)
        p.direction = .toPhone
        #expect(PairPreferences.target(explicit: nil, preferred: pair, pairs: [p]) == nil)
    }
    @Test func fieldsAndConflict() throws {
        let base = clip
        var phone = base, mac = base
        phone.pinned = true
        mac.group = UUID()
        let normal = try PairedClip.merge(base: base, phone: phone, mac: mac)
        #expect(normal.other == nil && normal.merged.pinned && normal.merged.group == mac.group)
        phone.text = "Edited on phone"
        mac.title = "Meeting"
        let separate = try PairedClip.merge(base: base, phone: phone, mac: mac)
        #expect(separate.merged.text == phone.text && separate.merged.title == mac.title && separate.other == nil)
        mac.text = "Edited on Mac"
        let both = try PairedClip.merge(base: base, phone: phone, mac: mac)
        #expect(both.merged.text == mac.text && both.other?.text == phone.text)
        #expect(both.other?.title == mac.title && both.merged.pinned)
        #expect(try PairedClip.merge(base: base, phone: phone, mac: mac) == both)
    }
    @Test func deletedGroupAndTombstone() throws {
        let base = clip
        var phone = base, mac = base
        let group = UUID()
        mac.group = group
        #expect(try PairedClip.merge(base: base, phone: phone, mac: mac, removedGroups: [group]).merged.group == nil)
        phone.deleted = true
        let deletion = try PairedClip.merge(base: base, phone: phone, mac: mac)
        #expect(deletion.merged.deleted && deletion.merged.text.isEmpty && deletion.other == mac)
        #expect(try PairedClip.merge(base: base, phone: phone, mac: base).other == nil)
        #expect(throws: CocoaError.self) { try PairedClip.merge(base: base, phone: clip, mac: mac) }
    }
    @Test func keyboardDoesNotGrantByPinAlone() {
        var access = KeyboardAccess()
        func eligible(_ text: String, _ authorized: Bool = false, privateItem: Bool = false) -> [KeyboardAccess.Section] {
            access.sections(text: text, group: "Travel", phrase: false, pinned: true, authorized: authorized,
                            privateItem: privateItem, kind: "text", created: now, now: now)
        }
        #expect(eligible("hello").isEmpty)
        #expect(eligible("hello", true) == [.pinned])
        access.recent = true
        access.groupNames.insert("Travel")
        #expect(eligible("hello") == [.groups, .recent])
        #expect(eligible("hello", true, privateItem: true).isEmpty)
        for s in ["验证码：123456", "file:///Users/test", "password=sample", "385721"] {
            #expect(eligible(s, true).isEmpty)
        }
    }
}
