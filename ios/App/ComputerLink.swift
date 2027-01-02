import SwiftUI
import VisionKit
import AVFoundation

@MainActor final class ComputerLink: ObservableObject {
    private static let key = "pasteMemo.pairedMacs"

    static func saved() throws -> [PairedDevice] {
        guard let data = UserDefaults.standard.data(forKey: Self.key) else { return [] }
        return try JSONDecoder().decode([PairedDevice].self, from: data)
    }
    @Published private(set) var known: [PairedDevice] = []
    @Published var selected: UUID?
    @Published var issue: String?
    @Published private(set) var sending = false
    @Published private(set) var sent: UUID?
    @Published private(set) var destination: UUID?
    private var receipt: Task<Void, Never>?
    private var sendingLink: PairStream?
    var current: PairedDevice? { known.first { $0.id == selected } }

    init() {
        do { known = try Self.saved() }
        catch { issue = error.localizedDescription }
    }

    private func store(_ list: [PairedDevice]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(list), forKey: Self.key)
        known = list
    }

    func add(_ peer: PairedDevice, secret: Data) throws {
        try PairVault.save(secret, for: peer.id)
        do { try store(known + [peer]) }
        catch { try PairVault.erase(peer.id); throw error }
        selected = peer.id
    }

    func remove(_ peer: PairedDevice) throws {
        if destination == peer.id { sendingLink?.close() }
        try PairVault.erase(peer.id)
        try store(known.filter { $0.id != peer.id })
        if selected == peer.id { selected = nil }
    }

    func copy(_ row: Record, to peer: PairedDevice) async {
        guard !sending else { return }
        receipt?.cancel()
        sending = true
        sent = nil
        destination = peer.id
        defer { sending = false; sendingLink?.close(); sendingLink = nil }
        do {
            let connection = try await PairStream.connect(name: peer.serviceName, pin: .fingerprint(peer.fingerprint))
            sendingLink = connection
            let timeout = Task {
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                connection.close()
            }
            defer { timeout.cancel() }
            let proof = try connection.reconnectProof(secret: PairVault.load(peer.id))
            try await connection.send(PairEvent.proof(proof))
            guard case .ready = try await connection.receive(PairEvent.self),
                  known.contains(peer), row.modelContext != nil, !row.isDeleted, !row.localOnly,
                  row.deviceID == nil || row.deviceID == peer.id, !MobilePrivacy.excluded(row.text)
            else { throw PairFailure.unexpected }
            let request = UUID()
            let id = row.id
            try await connection.send(PairEvent.copy(request, row.text, false))
            guard case .copied(request) = try await connection.receive(PairEvent.self) else { throw PairFailure.unexpected }
            sent = id
            receipt = Task {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                sent = nil
            }
        } catch { issue = String(localized: "pair.unsent") }
    }
}

struct PairMac: View {
    @ObservedObject var link: ComputerLink
    @Environment(\.dismiss) private var dismiss
    @State private var digits = ""
    @State private var scanning = false
    @State private var issue: String?
    @State private var stream: PairStream?
    @State private var comparison: String?
    @State private var expected: Data?
    @State private var attempt: UUID?
    @State private var waiting = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    if let comparison {
                        DeviceArt(phone: false)
                        Text("pair.compare").font(.headline)
                        Text(verbatim: comparison).font(.largeTitle.bold().monospacedDigit()).tracking(5)
                        if waiting { ProgressView("pair.wait") }
                        else { Button("pair.match") { confirm() }.buttonStyle(.bordered) }
                    } else if attempt != nil {
                        ProgressView()
                    } else {
                        if scanning {
                            Scanner(onCode: scan, onError: { issue = $0; scanning = false })
                                .aspectRatio(1, contentMode: .fit).clipShape(.rect(cornerRadius: 26))
                        } else {
                            Image(systemName: "qrcode.viewfinder").font(.system(size: 68)).foregroundStyle(.tint)
                        }
                        Text("pair.hint").multilineTextAlignment(.center).foregroundStyle(.secondary)
                        if DataScannerViewController.isSupported && !scanning {
                            Button("pair.scan", systemImage: "qrcode.viewfinder") {
                                Task {
                                    if await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable {
                                        issue = nil
                                        scanning = true
                                    } else { issue = String(localized: "pair.camera") }
                                }
                            }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                        }
                        Divider()
                        TextField("pair.manual", text: $digits)
                            .multilineTextAlignment(.center).font(.title3.monospacedDigit()).keyboardType(.numberPad)
                            .padding(14).background(Color(uiColor: .secondarySystemBackground), in: Capsule())
                            .onChange(of: digits) { _, value in
                                digits = String(value.filter { $0.isASCII && $0.isNumber }.prefix(8))
                            }
                        Button("pair.connect") { begin(digits, fingerprint: nil) }
                            .disabled(digits.count != 8)
                    }
                    if let issue { Text(issue).font(.subheadline).foregroundStyle(.secondary) }
                }.padding(28).frame(maxWidth: 440)
            }.navigationTitle("pair").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("cancel", systemImage: "xmark") { cancel(); dismiss() }
                } }
        }
        .onDisappear { cancel() }
        .task(id: attempt) {
            guard let token = attempt else { return }
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            if attempt == token { cancel(); issue = String(localized: "pair.expired") }
        }
    }

    private func cancel() {
        attempt = nil
        stream?.close()
        stream = nil
        comparison = nil
        waiting = false
    }

    private func scan(_ text: String) {
        guard scanning, attempt == nil else { return }
        scanning = false
        guard let invite = PairInvitation(payload: text) else {
            issue = String(localized: "pair.invalid")
            return
        }
        begin(invite.digits, fingerprint: invite.fingerprint)
    }

    private func begin(_ code: String, fingerprint: Data?) {
        let token = UUID()
        attempt = token
        expected = fingerprint
        digits = code
        scanning = false
        issue = nil
        Task {
            do {
                let pin = fingerprint.map(ServerPin.fingerprint) ?? .inviteCode(code)
                let connection = try await PairStream.connect(name: PairInvitation.service(for: code), pin: pin)
                guard attempt == token else { connection.close(); return }
                stream = connection
                comparison = try connection.comparisonCode()
            } catch {
                guard attempt == token else { return }
                cancel()
                issue = String(localized: "pair.failed")
            }
        }
    }

    private func confirm() {
        guard let stream, let token = attempt, !waiting else { return }
        waiting = true
        Task {
            do {
                try await stream.send(PairEvent.hello(UIDevice.current.model))
                guard case .welcome(let peer) = try await stream.receive(PairEvent.self),
                      attempt == token, peer.fingerprint.count == 32,
                      ServerPin.code(peer.fingerprint) == digits, expected == nil || peer.fingerprint == expected
                else { throw PairFailure.unexpected }
                try link.add(peer, secret: stream.pairingSecret())
                cancel()
                dismiss()
            } catch {
                guard attempt == token else { return }
                cancel()
                issue = String(localized: "pair.failed")
            }
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onError: (String) -> Void

    @MainActor final class Delegate: NSObject, DataScannerViewControllerDelegate {
        let read: (String) -> Void
        init(_ read: @escaping (String) -> Void) { self.read = read }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in addedItems {
                if let value = barcode.payloadStringValue { read(value); return }
            }
        }
    }

    func makeCoordinator() -> Delegate { Delegate(onCode) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let camera = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        camera.delegate = context.coordinator
        Task { @MainActor in
            do { try camera.startScanning() }
            catch { onError(error.localizedDescription) }
        }
        return camera
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ camera: DataScannerViewController, coordinator: Delegate) {
        camera.stopScanning()
    }
}
