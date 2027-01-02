import CryptoKit
import Foundation
import Network

extension PairInvitation {
    // Do not put the QR fingerprint (which encodes the manual code) in TXT.
    var offer: Data { Data(SHA256.hash(data: fingerprint)) }
    var displayName: String { NearbyMac.displayName(for: offer) }
    var announcement: NWListener.Service {
        var service = NWListener.Service(name: serviceName, type: PairStream.service,
                                         txtRecord: NWTXTRecord(["offer": offer.base64EncodedString()]))
        service.noAutoRename = true
        return service
    }
}

struct NearbyMac: Identifiable, Equatable, Sendable {
    let endpoint: NWEndpoint
    let name: String
    let offer: Data?

    var id: String { offer?.base64EncodedString() ?? name }
    var displayName: String { offer.map(Self.displayName) ?? "Mac · " + name.suffix(2) + "•• ••••" }
    static func displayName(for offer: Data) -> String {
        "Mac · " + offer.prefix(3).map { String(format: "%02X", $0) }.joined()
    }

    init?(_ endpoint: NWEndpoint, metadata: NWBrowser.Result.Metadata) {
        guard case let .service(name, _, _, _) = endpoint,
              name.hasPrefix("pm-join-"), name.count == 10,
              name.suffix(2).allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        self.endpoint = endpoint
        self.name = name
        if case let .bonjour(txt) = metadata, txt.getEntry(for: "offer") != nil {
            guard let text = txt["offer"], let data = Data(base64Encoded: text), data.count == 32 else { return nil }
            offer = data
        } else {
            // Older Macs are discoverable but still need the complete manual code.
            offer = nil
        }
    }

    static func distinct(_ values: [Self]) -> [Self] {
        var seen = Set<String>()
        return values.filter { seen.insert($0.id).inserted }.sorted { $0.displayName < $1.displayName }
    }

    static func browse(_ update: @Sendable ([Self]) async -> Void) async throws {
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: PairStream.service, domain: "local."), using: .tcp)
        let (events, sink) = AsyncThrowingStream<[Self], Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
        browser.stateUpdateHandler = { state in
            switch state {
            case .failed(let error): sink.finish(throwing: PairStream.discoveryFailure(error))
            case .waiting(let error):
                if PairStream.discoveryFailure(error) == .localAccessDenied {
                    sink.finish(throwing: PairFailure.localAccessDenied)
                } else { sink.yield([]) }
            case .cancelled: sink.finish()
            default: break
            }
        }
        browser.browseResultsChangedHandler = { found, _ in
            sink.yield(distinct(found.compactMap { Self($0.endpoint, metadata: $0.metadata) }))
        }
        defer { browser.cancel(); sink.finish() }
        browser.start(queue: DispatchQueue(label: "PasteMemo.nearby"))
        for try await devices in events {
            try Task.checkCancellation()
            await update(devices)
        }
    }
}
