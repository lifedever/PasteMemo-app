import Foundation
import Network
import Testing
@testable import PasteMemo

struct PairStreamTests {
    private func loopback(matching: Bool, manual: Bool = false, nearby: Bool = false,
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
        let pin: ServerPin = nearby ? .nearby(matching ? invitation.offer : Data(repeating: 0, count: 32)) :
            manual ? .inviteCode(matching ? invitation.digits : invalid) :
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

    enum ReceiptCase: CaseIterable { case success, saveFailed, readFailed, wrongKey, noReady, wrongMac, cancelled }

    @Test(arguments: ReceiptCase.allCases)
    func confirmationRequiresStoredCredential(_ scenario: ReceiptCase) async throws {
        try await loopback(matching: true) { client, server in
            let peer = PairedDevice(id: UUID(), name: "Mac", fingerprint: Data(repeating: 5, count: 32))
            let secret = try server.pairingSecret()
            let phone = Task { @MainActor in
                defer { client.close() }
                var stored: Data?
                var visible: PairedDevice?
                var inserted = false
                let pin = ServerPin.nearby(PairInvitation(peer.fingerprint).offer)
                do {
                    try await client.pairPhone(name: "Phone", pin: pin, current: { scenario != .cancelled }, save: { key, id in
                        #expect(peer.id == id)
                        if scenario == .saveFailed { throw NSError(domain: NSOSStatusErrorDomain, code: -34018) }
                        inserted = true
                        stored = key
                    }, load: { _ in
                        if scenario == .readFailed { throw PairFailure.expired }
                        return scenario == .wrongKey ? Data(repeating: 0, count: 32) : try #require(stored)
                    }, erase: { id in
                        #expect(id == peer.id)
                        stored = nil
                    }, publish: { visible = $0 })
                    #expect(scenario == .success)
                } catch {
                    #expect(scenario != .success)
                    if scenario == .saveFailed { #expect((error as NSError).code == -34018) }
                }
                #expect(inserted == (scenario != .saveFailed && scenario != .wrongMac && scenario != .cancelled))
                #expect(stored == (scenario == .success ? secret : nil))
                #expect(visible == (scenario == .success ? peer : nil))
            }
            guard case .requestPairing("Phone") = try await server.receive(PairEvent.self) else {
                throw PairFailure.unexpected
            }
            let other = PairedDevice(id: peer.id, name: peer.name, fingerprint: Data(repeating: 9, count: 32))
            var confirmed = false
            do {
                try await server.awaitPhoneReceipt(scenario == .wrongMac ? other : peer, secret: secret)
                confirmed = true
                if scenario != .noReady { try await server.send(PairEvent.ready) }
            } catch {
                #expect(scenario != .success && scenario != .noReady)
            }
            server.close()
            #expect(confirmed == (scenario == .success || scenario == .noReady))
            await phone.value
        }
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

    private func exchange(_ phone: TransferDesk, _ mac: TransferDesk, peer: UUID,
                          job: FileJob? = nil) async throws {
        try await loopback(matching: true) { client, server in
            async let service: Void = {
                guard case .files(let command) = try await server.receive(PairEvent.self) else { throw PairFailure.unexpected }
                try await mac.serve(command, peer: peer, link: server)
            }()
            if let job { try await phone.request(job, peer: peer, link: client) }
            else { _ = try await phone.refresh(peer: peer, link: client) }
            try await service
        }
    }

    @Test(arguments: [false, true])
    func pairedFileConsent(upload: Bool) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let destination = root.appending(path: "receive")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appending(path: "sample.bin")
        let bytes = Data(repeating: 8, count: TransferBlock.limit + 17)
        try bytes.write(to: input)
        let macRoot = root.appending(path: "mac")
        let phoneRoot = root.appending(path: "phone")
        let phone = await TransferDesk(root: phoneRoot)
        let mac = await TransferDesk(root: macRoot)
        let peer = UUID()
        let original = try await (upload ? phone : mac).send([input], to: peer)[0]
        try await exchange(phone, mac, peer: UUID())
        #expect(await phone.jobs.count == (upload ? 1 : 0))
        try await exchange(phone, mac, peer: peer, job: upload ? original : nil)
        let receiver = upload ? mac : phone
        let pending = try #require(await receiver.jobs.first)
        #expect(pending.state == .waiting)
        #expect(pending.bookmark == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        var altered = FileOffer(id: pending.offer.id, revision: UUID(), name: "other.bin", size: 0)
        do {
            _ = try await receiver.register(altered, from: peer)
            Issue.record("Must reject another revision under the same grant")
        } catch TransferFault.mismatchedJob {}
        altered = FileOffer(id: UUID(), revision: UUID(), name: "../other", size: 0)
        do {
            _ = try await receiver.register(altered, from: peer)
            Issue.record("Must not accept a path")
        } catch TransferFault.invalidName {}
        let accepted = try await receiver.accept(pending, in: destination)
        try await receiver.set(.paused, for: accepted)
        let paused = try #require(await receiver.jobs.first)
        try await receiver.set(.ready, for: paused)
        let client = await TransferDesk(root: phoneRoot)
        let server = await TransferDesk(root: macRoot)
        let next = try #require(await client.jobs.first)
        try await exchange(client, server, peer: peer, job: next)
        let sent = try #require(await client.jobs.first)
        let received = try #require(await server.jobs.first)
        #expect(sent.state == .done && received.state == .done)
        #expect(sent.bookmark == nil && received.bookmark == nil)
        #expect(sent.digest != nil && sent.digest == received.digest)
        #expect(try Data(contentsOf: destination.appending(path: "sample.bin")) == bytes)
        // Restore only the sender's pre-ack state. The receiver must answer
        // from its durable receipt even if the user has moved the completed file.
        var interrupted = upload ? sent : received
        interrupted.state = .ready
        interrupted.bookmark = original.bookmark
        let senderRoot = upload ? phoneRoot : macRoot
        try PropertyListEncoder().encode([interrupted]).write(to: senderRoot.appending(path: "jobs.plist"))
        let moved = root.appending(path: "moved")
        try FileManager.default.moveItem(at: destination.appending(path: "sample.bin"), to: moved)
        let restored = await TransferDesk(root: senderRoot)
        try await exchange(upload ? restored : client, upload ? server : restored, peer: peer,
                           job: upload ? interrupted : sent)
        #expect(await restored.jobs.first?.state == .done)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
        try FileManager.default.moveItem(at: moved, to: destination.appending(path: "sample.bin"))
        try await client.revoke(peer)
        do {
            _ = try await client.register(original.offer, from: peer)
            Issue.record("A delayed inventory must not recreate a revoked job")
        } catch TransferFault.mismatchedJob {}
        #expect(await TransferDesk(root: phoneRoot).jobs.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path) == ["sample.bin"])
    }
}

extension PairStreamTests {
    @Test func discoveryFiltersUnrelatedServicesAndExplainsAccessDenial() {
        let target = NWEndpoint.service(name: "pm-join-12", type: PairStream.service, domain: "local.", interface: nil)
        #expect(PairStream.matches(target, name: "pm-join-12"))
        #expect(!PairStream.matches(target, name: "pm-join-21"))
        #expect(!PairStream.matches(.hostPort(host: "localhost", port: .https), name: "localhost"))
        #expect(PairStream.discoveryFailure(.dns(Int32(kDNSServiceErr_PolicyDenied))) == .localAccessDenied)
        #expect(PairStream.discoveryFailure(.posix(.ENETDOWN)) == .discoveryFailed)
    }
}

extension PairStreamTests {
    @Test func nearbyInvitationRequiresExactOffer() async throws {
        try await loopback(matching: true, nearby: true)
        try await loopback(matching: false, nearby: true)
    }

    @Test func nearbyDoesNotExposeManualCredentialsOrMergeDistinctOffers() throws {
        let invite = PairInvitation(Data(repeating: 17, count: 32))
        let other = PairInvitation(Data(repeating: 17, count: 31) + Data([18]))
        let endpoint = NWEndpoint.service(name: invite.serviceName, type: PairStream.service, domain: "local.", interface: nil)
        let txt = try #require(invite.announcement.txtRecordObject)
        #expect(txt["offer"] == invite.offer.base64EncodedString())
        #expect(invite.offer != invite.fingerprint)
        let candidate = try #require(NearbyMac(endpoint, metadata: .bonjour(txt)))
        let second = try #require(NearbyMac(endpoint, metadata: .bonjour(NWTXTRecord(["offer": other.offer.base64EncodedString()]))))
        #expect(candidate.displayName == invite.displayName)
        #expect(candidate.displayName != second.displayName)
        #expect(NearbyMac.distinct([candidate, candidate, second]).count == 2)
        #expect(NearbyMac.distinct([]).isEmpty)
        let pin = ServerPin.nearby(invite.offer)
        #expect(pin.accepts(fingerprint: invite.fingerprint))
        #expect(!pin.accepts(fingerprint: other.fingerprint))
        #expect(!pin.accepts(fingerprint: Data()))
        let old = try #require(NearbyMac(endpoint, metadata: .none))
        #expect(old.offer == nil)
        #expect(NearbyMac(endpoint, metadata: .bonjour(NWTXTRecord(["offer": "bad"]))) == nil)
        for name in ["pm-join-aa", "pm-join-123", "pm-" + UUID().uuidString, "unrelated"] {
            #expect(NearbyMac(.service(name: name, type: PairStream.service, domain: "local.", interface: nil),
                              metadata: .none) == nil)
        }
    }
}
