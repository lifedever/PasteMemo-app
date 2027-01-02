import Foundation
import Security
import Testing
@testable import UpdateKit
@testable import PasteMemo

struct UpdateMigrationTests {
    @Test func missingPermissionDoesNotBlockMigrationReceipt() {
        #expect(UpdateDistribution.legacy.promptsForAccessibilityOnLaunch)
        #expect(!UpdateDistribution.bridge.promptsForAccessibilityOnLaunch)
        #expect(!UpdateDistribution.successor.promptsForAccessibilityOnLaunch)
    }

    @Test func trustIsDirectional() throws {
        let bridge = UpdateDistribution(info: ["PasteMemoDistribution": "bridge"])
        let next = UpdateDistribution(info: ["PasteMemoDistribution": "successor"])
        #expect(UpdateDistribution(info: [:]).manifest == "latest.json")
        #expect(bridge.manifest == "latest-v2.json")
        #expect(next.manifest == bridge.manifest)
        #expect(bridge.accepts(next, matchesOriginal: false))
        #expect(bridge.accepts(bridge, matchesOriginal: true))
        #expect(next.accepts(next, matchesOriginal: true))
        #expect(!bridge.accepts(bridge, matchesOriginal: false))
        #expect(!next.accepts(next, matchesOriginal: false))
        #expect(!next.accepts(bridge, matchesOriginal: true))
        #expect(!next.accepts(.legacy, matchesOriginal: true))
        for (role, team) in [(bridge, "D758WSKVNP"), (next, "8KAH2JNPQ2")] {
            var rule: SecRequirement?
            #expect(SecRequirementCreateWithString(role.requirement as CFString, [], &rule) == errSecSuccess)
            #expect(role.requirement.contains(team))
            #expect(role.requirement.contains("com.lifedever.pastememo"))
            #expect(role.requirement.contains("1.2.840.113635.100.6.1.13"))
        }
    }

    @Test(arguments: [true, false])
    func upgradeChain(useBeta: Bool) throws {
        let entry = #"{"url":"https://example.org/app.dmg","size":3,"sha256":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}"#
        func feed(_ version: String, beta: String? = nil) throws -> ChannelView {
            func fields(_ version: String) -> String {
                #""version":"\#(version)","downloads":{},"checksums":{"arm64":\#(entry)}"#
            }
            let extra = beta.map { #","beta":{\#(fields($0))}"# } ?? ""
            let data = Data("{\(fields(version))\(extra)}".utf8)
            return pickChannel(info: try JSONDecoder().decode(LatestInfo.self, from: data), useBeta: useBeta)
        }
        let bridge = try feed("1.21.4")
        for installed in ["1.21.2", "1.21.3-beta.2"] {
            #expect(SemanticVersion.isNewer(remote: bridge.version, current: installed))
        }
        let next = try feed("2.0.0", beta: "2.0.1-beta.1")
        #expect(next.version == (useBeta ? "2.0.1-beta.1" : "2.0.0"))
        #expect(SemanticVersion.isNewer(remote: next.version, current: bridge.version))
        #expect(next.download(for: "arm64", distribution: .bridge)?.size == 3)
        #expect(next.download(for: "x86_64", distribution: .bridge) == nil)
        let promoted = try feed("2.0.1", beta: "2.0.1-beta.1")
        #expect(!promoted.isBeta)
        #expect(SemanticVersion.isNewer(remote: promoted.version, current: next.version))
        #expect(!SemanticVersion.isNewer(remote: bridge.version, current: promoted.version))
    }

    @Test func incompleteManifest() throws {
        for checksum in ["{}", #"{"arm64":{"url":"https://example.org/app","size":3,"sha256":"bad"}}"#] {
            let json = #"{"version":"2.0.0","downloads":{"arm64":"https://example.org/app"},"checksums":\#(checksum)}"#
            let channel = pickChannel(info: try JSONDecoder().decode(LatestInfo.self, from: Data(json.utf8)), useBeta: false)
            #expect(channel.download(for: "arm64", distribution: .legacy) != nil)
            #expect(channel.download(for: "arm64", distribution: .bridge) == nil)
            #expect(channel.download(for: "arm64", distribution: .successor) == nil)
        }
        #expect(DownloadDelegate.matchesSize(3, manifest: 3, response: -1))
        #expect(!DownloadDelegate.matchesSize(4, manifest: 3, response: 4))
        #expect(!DownloadDelegate.matchesSize(3, manifest: 3, response: 4))
    }

    @Test func imageChangedAfterDownload() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let digest = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        try Data("abc".utf8).write(to: file)
        try DownloadDelegate.verifyDigest(file, expected: digest)
        try Data("abd".utf8).write(to: file)
        #expect(throws: UpdateTransaction.Failure.wrongPackage) {
            try DownloadDelegate.verifyDigest(file, expected: digest)
        }
    }

    @MainActor
    @Test func lateCompletionCannotReplaceRetry() async throws {
        let checker = UpdateChecker()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = root.appendingPathComponent("first.dmg")
        let retry = root.appendingPathComponent("retry.dmg")
        try Data([1]).write(to: first)
        try Data([2]).write(to: retry)
        checker.latestVersion = "2.0.0"
        let stale = checker.makeDownloadDelegate(for: first)
        checker.cancelDownload()
        checker.latestVersion = "2.0.1"
        let active = checker.makeDownloadDelegate(for: retry)
        active.onComplete(retry)
        stale.onComplete(first)
        stale.onError("cancelled")
        for _ in 0..<100 where !checker.downloadComplete || FileManager.default.fileExists(atPath: first.path) {
            await Task.yield()
        }
        #expect(checker.downloadComplete)
        #expect(checker.downloadedFileURL == retry)
        #expect(checker.lastIssue == nil)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(try Data(contentsOf: retry) == Data([2]))
    }
}
