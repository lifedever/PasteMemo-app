import Foundation
import Security

/// The installed app's sealed Info.plist selects the migration path. Neither
/// the update feed nor arguments passed to the helper can change it.
package enum UpdateDistribution: String {
    case legacy, bridge, successor

    package init(info: [String: Any]) {
        self = (info["PasteMemoDistribution"] as? String).flatMap(Self.init(rawValue:)) ?? .legacy
    }

    package var manifest: String { self == .legacy ? "latest.json" : "latest-v2.json" }

    // An unattended migration must reach confirmLaunch even if the new
    // identity has no Accessibility grant. The status menu offers recovery.
    package var promptsForAccessibilityOnLaunch: Bool { self == .legacy }

    var requirement: String {
        let team = self == .successor ? "8KAH2JNPQ2" : "D758WSKVNP"
        return """
        identifier "com.lifedever.pastememo" and anchor apple generic and \
        certificate 1[field.1.2.840.113635.100.6.2.6] exists and \
        certificate leaf[field.1.2.840.113635.100.6.1.13] exists and \
        certificate leaf[subject.OU] = "\(team)"
        """
    }

    func accepts(_ target: Self, matchesOriginal: Bool) -> Bool {
        switch (self, target) {
        case (.bridge, .successor): true
        case (.bridge, .bridge), (.successor, .successor): matchesOriginal
        default: false
        }
    }

    func verify(original: SecStaticCode, replacement: SecStaticCode, target: Self,
                flags: SecCSFlags, matchesOriginal: Bool) throws {
        if self == .legacy {
            guard matchesOriginal else { throw UpdateTransaction.Failure.invalidSignature }
            return
        }
        func matches(_ code: SecStaticCode, _ distribution: Self) -> Bool {
            var rule: SecRequirement?
            guard SecRequirementCreateWithString(distribution.requirement as CFString, [], &rule) == errSecSuccess,
                  let rule else { return false }
            return SecStaticCodeCheckValidity(code, flags, rule) == errSecSuccess
        }
        guard accepts(target, matchesOriginal: matchesOriginal),
              matches(original, self), matches(replacement, target)
        else { throw UpdateTransaction.Failure.invalidSignature }
    }
}
