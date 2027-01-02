import Foundation

/// One binding per confirmed pair. A change of display name never moves data.
struct PairPreferences: Codable, Equatable, Identifiable, Sendable {
    enum Direction: String, Codable, CaseIterable {
        case off, toPhone, toMac, both

        func permits(to destination: Endpoint) -> Bool {
            self == .both || (destination == .phone ? self == .toPhone : self == .toMac)
        }
    }
    enum Endpoint: String, Codable { case phone, mac }
    enum Scope: String, Codable, CaseIterable { case all, recent, pinned, groups, manual }

    let id: UUID
    var name: String
    var direction: Direction = .off
    var scope: Scope = .pinned
    var recentDays = 7
    var groups: Set<UUID> = []
    var includePhrases = false
    var automaticallyCopy = false

    func allows(_ clip: PairedClip, to destination: Endpoint, explicit: Bool, now: Date) -> Bool {
        guard id == clip.pair, direction.permits(to: destination), clip.canExport else { return false }
        if includePhrases && clip.phrase { return true }
        switch scope {
        case .all: return true
        case .pinned: return clip.pinned
        case .groups: return clip.group.map(groups.contains) == true
        case .manual: return explicit
        case .recent: return recentDays > 0 && clip.created >= now.addingTimeInterval(-86400 * Double(recentDays))
        }
    }

    static func target(explicit: UUID?, preferred: UUID?, pairs: [Self]) -> UUID? {
        guard let id = explicit ?? preferred else { return nil }
        return pairs.first { $0.id == id && $0.direction.permits(to: .mac) }?.id
    }
}

struct PairedClip: Equatable, Codable, Sendable, Identifiable {
    let id: UUID
    let pair: UUID
    let created: Date
    var text: String
    var title = ""
    var group: UUID?
    var pinned = false
    var phrase = false
    var deleted = false

    var canExport: Bool {
        !deleted && !MobilePrivacy.excluded(text) && !MobilePrivacy.excluded(title)
    }

    struct Resolution: Equatable, Sendable {
        var merged: PairedClip
        var other: PairedClip?
    }

    /// Both sides use the same orientation. Keep the computer's version in the
    /// primary slot on a disagreement, without discarding the phone's changes.
    static func merge(base: Self, phone: Self, mac: Self, removedGroups: Set<UUID> = []) throws -> Resolution {
        guard [phone, mac].allSatisfy({ $0.id == base.id && $0.pair == base.pair && $0.created == base.created }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        func detached(_ clip: Self) -> Self {
            var result = clip
            if let group = clip.group, removedGroups.contains(group) { result.group = nil }
            return result
        }
        if phone.deleted || mac.deleted {
            let edited = phone.deleted ? mac : phone
            var tombstone = base
            tombstone.deleted = true
            tombstone.text = ""
            tombstone.title = ""
            tombstone.group = nil
            tombstone.pinned = false
            tombstone.phrase = false
            return Resolution(merged: tombstone, other: edited.deleted || edited == base ? nil : detached(edited))
        }
        var conflict = false
        var primary = mac
        var alternate = phone
        func reconcile<T: Equatable>(_ key: WritableKeyPath<Self, T>) {
            let p = phone[keyPath: key], m = mac[keyPath: key], old = base[keyPath: key]
            if p == m { return }
            if m == old { primary[keyPath: key] = p }
            else if p == old { alternate[keyPath: key] = m }
            else { conflict = true }
        }
        reconcile(\.text)
        reconcile(\.title)
        reconcile(\.pinned)
        reconcile(\.phrase)
        reconcile(\.group)
        let merged = detached(primary), other = detached(alternate)
        return Resolution(merged: merged, other: conflict && merged != other ? other : nil)
    }
}

enum MobilePrivacy {
    static func excluded(_ text: String) -> Bool {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return false }
        if SensitiveDetector.containsProtectedText(clean) || VerificationCodeExtractor.isLikelyVerificationMessage(clean) { return true }
        return clean.range(of: #"(?i)(?:验证码|驗證碼|校验码|动态码|密码|密碼|口令|passcode|password|verification code|one.time code|\botp\b)|^\d{4,8}$|(?:^|\s)(?:file:/{1,3}|/(?:Users|Volumes|private|var|home)/)"#, options: .regularExpression) != nil
    }
}

struct KeyboardAccess: Codable, Equatable, Sendable {
    var recent = false
    var groupNames: Set<String> = []

    enum Section: String, Codable, CaseIterable { case phrases, pinned, groups, recent }
    func sections(text: String, group: String, phrase: Bool, pinned: Bool, authorized: Bool,
                  privateItem: Bool, kind: String, created: Date, now: Date) -> [Section] {
        guard !privateItem, ["text", "link", "code", "color"].contains(kind),
              !text.isEmpty, !MobilePrivacy.excluded(text), !MobilePrivacy.excluded(group) else { return [] }
        var result = [Section]()
        if phrase && authorized { result.append(.phrases) }
        if pinned && authorized { result.append(.pinned) }
        if !group.isEmpty && groupNames.contains(group) { result.append(.groups) }
        if recent && created >= now.addingTimeInterval(-86400) { result.append(.recent) }
        return result
    }
}
