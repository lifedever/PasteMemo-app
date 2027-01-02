import Foundation
import Network
import Testing
@testable import PasteMemo

struct PairStreamTests {
    private func loopback(matching: Bool, manual: Bool = false) async throws {
        let identity = try PairIdentity()
        let parameters = try PairStream.server(identity: identity.identity())
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let (connections, incoming) = AsyncStream<NWConnection>.makeStream()
        let (ports, ready) = AsyncThrowingStream<NWEndpoint.Port, Error>.makeStream()
        listener.newConnectionHandler = { incoming.yield($0) }
        listener.stateUpdateHandler = { [weak listener] state in
            if case .ready = state, let port = listener?.port { ready.yield(port) }
            if case .failed(let e) = state { ready.finish(throwing: e) }
        }
        let queue = DispatchQueue(label: "PasteMemo.pair-test")
        let stop = DispatchWorkItem { ready.finish(); incoming.finish(); listener.cancel() }
        queue.asyncAfter(deadline: .now() + 20, execute: stop)
        defer { stop.cancel(); listener.cancel(); incoming.finish(); ready.finish() }
        listener.start(queue: queue)
        var portsIterator = ports.makeAsyncIterator()
        guard let port = try await portsIterator.next() else { throw PairFailure.expired }
        let invitation = PairInvitation(identity.fingerprint)
        #expect(PairInvitation(payload: invitation.payload) == invitation)
        #expect(PairInvitation(payload: "https://example.com") == nil)
        let invalid = invitation.digits == "00000000" ? "00000001" : "00000000"
        let pin: ServerPin = manual ? .inviteCode(matching ? invitation.digits : invalid) :
            .fingerprint(matching ? identity.fingerprint : Data(repeating: 0, count: 32))
        let client = PairStream(NWConnection(host: "127.0.0.1", port: port,
            using: PairStream.client(pin: pin)))
        async let dial: Void = client.start()
        var iterator = connections.makeAsyncIterator()
        guard let connection = await iterator.next() else { throw PairFailure.expired }
        let server = PairStream(connection)
        defer { server.close(); client.close() }
        async let accept: Void = server.start()
        do { _ = try await (dial, accept) }
        catch let NWError.tls(code) {
            if matching { throw NWError.tls(code) }
            return
        }
        #expect(matching)
        let label = "EXPORTER-PasteMemo-verification"
        let left = try client.exported(label)
        let right = try server.exported(label)
        #expect(left == right && left.count == 32)
        let secret = try client.pairingSecret()
        #expect(try server.pairingSecret() == secret)
        #expect(try server.comparisonCode() == client.comparisonCode())
        let proof = try client.reconnectProof(secret: secret)
        try server.verify(proof, secret: secret)
        #expect(throws: PairFailure.self) { try server.verify(proof, secret: Data(repeating: 0, count: 32)) }
        let value = TransferBlock(session: UUID(), offset: 0, bytes: Data(repeating: 37, count: TransferBlock.limit), digest: Data())
        async let sent: Void = client.send(value)
        let received = try await server.receive(TransferBlock.self)
        try await sent
        #expect(received.bytes == value.bytes)
        try await server.send([Int(9001)])
        let result = try await client.receive([Int].self)
        #expect(result == [9001])
    }

    @Test func encryptedLoopback() async throws { try await loopback(matching: true) }
    @Test func codeMatches() async throws { try await loopback(matching: true, manual: true) }
    @Test func codeMismatch() async throws { try await loopback(matching: false, manual: true) }
    @Test func incorrectCredential() async throws { try await loopback(matching: false) }
}
