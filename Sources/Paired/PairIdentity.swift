#if os(macOS)
import Foundation
import Security
import CryptoKit
import X509

struct PairIdentity: Codable, Sendable {
    let certificate: Data
    private let privateKey: Data
    var fingerprint: Data { Data(SHA256.hash(data: certificate)) }

    init() throws {
        let key = P256.Signing.PrivateKey()
        let name = try DistinguishedName { CommonName("pastememo.local") }
        let now = Date()
        let extensions = try Certificate.Extensions {
            Critical(BasicConstraints.notCertificateAuthority)
            Critical(KeyUsage(digitalSignature: true))
            try ExtendedKeyUsage([.serverAuth])
            SubjectAlternativeNames([.dnsName("pastememo.local")])
        }
        let leaf = try Certificate(
            version: .v3, serialNumber: .init(), publicKey: .init(key.publicKey),
            notValidBefore: now.addingTimeInterval(-300),
            notValidAfter: now.addingTimeInterval(365 * 86400),
            issuer: name, subject: name, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: extensions, issuerPrivateKey: .init(key))
        certificate = Data(try leaf.serializeAsPEM().derBytes)
        privateKey = key.x963Representation
    }

    func identity() throws -> SecIdentity {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                                           kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        guard let cert = SecCertificateCreateWithData(nil, certificate as CFData),
              let key = SecKeyCreateWithData(privateKey as CFData, attributes as CFDictionary, nil),
              let identity = SecIdentityCreate(nil, cert, key) else { throw PairFailure.unexpected }
        return identity
    }
}
#endif
