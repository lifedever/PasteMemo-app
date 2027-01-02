import Foundation
import Network
import Testing
@testable import PasteMemo

struct PairStreamTests {
    private func loopback(matching: Bool, manual: Bool = false,
                          exchange: ((PairStream, PairStream) async throws -> Void)? = nil) async throws {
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
        if let exchange { try await exchange(client, server); return }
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

    @Test(arguments: [false, true])
    func interruptedFileRoundTrip(reverse: Bool) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        let output = root.appending(path: "received")
        try fm.createDirectory(at: output, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let input = root.appending(path: "example.bin")
        let journal = root.appending(path: "checkpoint")
        let peer = UUID(), target = UUID()
        let payload = Data(repeating: 42, count: TransferBlock.limit * 2) + Data([1, 4, 9])
        try payload.write(to: input)
        let version = try TransferReader(localFile: input).version
        let offer = FileOffer(id: UUID(), revision: UUID(), name: input.lastPathComponent, size: version.size)
        let destination = output.appending(path: offer.name)
        let first = UInt64(TransferBlock.limit)
        try await loopback(matching: true) { client, server in
            let sender = reverse ? server : client, receiver = reverse ? client : server
            async let sending: Void = FileExchange.send(offer, from: input, version: version, over: sender) { _ in }
            do {
                try await FileExchange.receive(offer, from: peer, to: output, target: target,
                                               journal: journal, over: receiver) { bytes in
                    if bytes == first { throw CancellationError() }
                }
                Issue.record("Receiver should stop at the first durable checkpoint")
            } catch is CancellationError {}
            do {
                try await sending
                Issue.record("A partial write must never acknowledge the whole transfer")
            } catch {}
        }
        #expect(!fm.fileExists(atPath: destination.path))
        // Re-open twice. The second replay simulates losing the final receipt.
        for start in [first, offer.size] {
            try await loopback(matching: true) { client, server in
                let sender = reverse ? server : client, receiver = reverse ? client : server
                let offsets = ByteLog()
                async let sending: Void = FileExchange.send(offer, from: input, version: version, over: sender) {
                    await offsets.append($0)
                }
                try await FileExchange.receive(offer, from: peer, to: output, target: target,
                                               journal: journal, over: receiver) { _ in }
                try await sending
                let log = await offsets.values
                #expect(log.first == start)
                #expect(log.last == offer.size)
                #expect(try Data(contentsOf: destination) == payload)
                #expect(try fm.contentsOfDirectory(atPath: output.path) == [offer.name])
            }
        }
    }

    private actor ByteLog {
        var values = [UInt64]()
        func append(_ bytes: UInt64) { values.append(bytes) }
    }
}
