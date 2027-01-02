import Foundation
import Network
import CryptoKit
import Security

enum PairFailure: Error, Equatable {
    case closed, unexpected, expired, oversized, noExporter
    case notFound, localAccessDenied, discoveryFailed
}

/// A single TLS stream. Callers own one receive loop per stream and issue one send per frame.
final class PairStream: Sendable {
    static let service = "_pastememo._tcp"
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "PasteMemo.device")
    static let frameLimit = TransferBlock.limit + 256 * 1024

    init(_ connection: NWConnection) { self.connection = connection }
    deinit { connection.cancel() }
    func close() { connection.cancel() }

    static func client(pin: ServerPin) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            let server = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let certs = SecTrustCopyCertificateChain(server) as? [SecCertificate],
                  certs.count == 1, let leaf = certs.first,
                  pin.accepts(certificate: SecCertificateCopyData(leaf) as Data),
                  SecTrustSetAnchorCertificates(server, [leaf] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(server, true) == errSecSuccess,
                  SecTrustSetNetworkFetchAllowed(server, false) == errSecSuccess,
                  SecTrustSetPolicies(server, SecPolicyCreateSSL(true, "pastememo.local" as CFString)) == errSecSuccess
            else { complete(false); return }
            complete(SecTrustEvaluateWithError(server, nil))
        }, DispatchQueue(label: "PasteMemo.pin"))
        return parameters(tls)
    }

    static func server(identity: SecIdentity) throws -> NWParameters {
        let tls = NWProtocolTLS.Options()
        guard let local = sec_identity_create(identity) else { throw PairFailure.unexpected }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, local)
        return parameters(tls)
    }

    private static func parameters(_ tls: NWProtocolTLS.Options) -> NWParameters {
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv13)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let params = NWParameters(tls: tls, tcp: tcp)
        params.prohibitedInterfaceTypes = [.cellular]
        return params
    }

    func start() async throws {
        let (states, sink) = AsyncStream<NWConnection.State>.makeStream()
        connection.stateUpdateHandler = { state in sink.yield(state) }
        let timeout = DispatchWorkItem { [connection] in connection.cancel() }
        queue.asyncAfter(deadline: .now() + 15, execute: timeout)
        connection.start(queue: queue)
        defer { timeout.cancel(); connection.stateUpdateHandler = nil; sink.finish() }
        for await state in states {
            switch state {
            case .ready: return
            case .waiting(let error), .failed(let error): throw error
            case .cancelled: throw PairFailure.closed
            default: break
            }
        }
        throw CancellationError()
    }

    /// Bind the comparison code and the reconnect credential to this TLS handshake.
    func exported(_ label: String) throws -> Data {
        guard let tls = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
              let bytes = sec_protocol_metadata_create_secret(tls.securityProtocolMetadata, label.utf8.count, label, 32)
        else { throw PairFailure.noExporter }
        return Data(bytes as DispatchData)
    }

    func send<T: Encodable & Sendable>(_ value: T) async throws {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let bytes = try encoder.encode(value)
        guard bytes.count <= Self.frameLimit else { throw PairFailure.oversized }
        var packet = withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) }
        packet.append(bytes)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: packet, completion: .contentProcessed { problem in
                if let problem { done.resume(throwing: problem) } else { done.resume() }
            })
        }
    }

    private func read(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { done in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { bytes, _, _, error in
                if let error { done.resume(throwing: error) }
                else if let bytes, bytes.count == count { done.resume(returning: bytes) }
                else { done.resume(throwing: PairFailure.closed) }
            }
        }
    }

    func receive<T: Decodable & Sendable>(_ type: T.Type) async throws -> T {
        let header = try await read(4)
        let length = header.reduce(0) { ($0 << 8) | Int($1) }
        guard (1...Self.frameLimit).contains(length) else { throw PairFailure.oversized }
        let bytes = try await read(length)
        return try PropertyListDecoder().decode(type, from: bytes)
    }
}
enum ServerPin: Sendable {
    case fingerprint(Data)
    case inviteCode(String)
    case nearby(Data)

    static func code(_ fingerprint: Data) -> String {
        let value = fingerprint.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return String(format: "%08llu", value % 100_000_000)
    }

    func accepts(certificate: Data) -> Bool {
        accepts(fingerprint: Data(SHA256.hash(data: certificate)))
    }

    func accepts(fingerprint hash: Data) -> Bool {
        guard hash.count == 32 else { return false }
        switch self {
        case .fingerprint(let expected): return hash == expected
        case .nearby(let offer): return PairInvitation(hash).offer == offer
        case .inviteCode(let digits): return Self.code(hash) == digits
        }
    }
}
