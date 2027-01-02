import Foundation
import Security
import CryptoKit
import Network

struct PairedDevice: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let name: String
    let fingerprint: Data
    var shortID: String { String(id.uuidString.prefix(6)) }
    var serviceName: String { "pm-" + id.uuidString.lowercased() }
}

/// The two sides store only their own credentials. No persona is an Apple signing identity.
enum PairVault {
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: id.uuidString,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "PasteMemo") + ".pairing.v1",
         kSecUseDataProtectionKeychain as String: true]
    }

    static func save(_ data: Data, for id: UUID) throws {
        var q = query(id)
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func load(_ id: UUID) throws -> Data {
        var q = query(id)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        guard status == errSecSuccess, let bytes = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return bytes
    }

    static func erase(_ id: UUID) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

struct PairInvitation: Equatable, Sendable {
    let fingerprint: Data
    var digits: String { ServerPin.code(fingerprint) }
    var serviceName: String { Self.service(for: digits) }
    static func service(for code: String) -> String { "pm-join-" + String(code.prefix(2)) }
    var payload: String { "pastememo:join:1:" + fingerprint.base64EncodedString() }

    init(_ fingerprint: Data) { self.fingerprint = fingerprint }

    init?(payload: String) {
        let prefix = "pastememo:join:1:"
        guard payload.hasPrefix(prefix), let data = Data(base64Encoded: String(payload.dropFirst(prefix.count))),
              data.count == 32 else { return nil }
        self.init(data)
    }
}

enum PairEvent: Codable, Sendable {
    case welcome(PairedDevice)
    case hello(String)
    case approved
    case proof(Data)
    case ready
    case copy(UUID, String, Bool)
    case copied(UUID)
    case files(FileCommand)
    case refused
}

extension PairStream {
    func comparisonCode() throws -> String {
        String(ServerPin.code(try exported("EXPORTER-PasteMemo-Compare")).suffix(6))
    }

    func pairingSecret() throws -> Data { try exported("EXPORTER-PasteMemo-Device") }

    func reconnectProof(secret: Data) throws -> Data {
        let channel = try exported("EXPORTER-PasteMemo-Client")
        return Data(HMAC<SHA256>.authenticationCode(for: channel, using: SymmetricKey(data: secret)))
    }

    func verify(_ proof: Data, secret: Data) throws {
        let channel = try exported("EXPORTER-PasteMemo-Client")
        guard HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: channel, using: SymmetricKey(data: secret))
        else { throw PairFailure.unexpected }
    }

    static func connect(name: String, pin: ServerPin) async throws -> PairStream {
        let endpoint = NWEndpoint.service(name: name, type: service, domain: "local.", interface: nil)
        let link = PairStream(NWConnection(to: endpoint, using: client(pin: pin)))
        try await link.start()
        return link
    }
}
