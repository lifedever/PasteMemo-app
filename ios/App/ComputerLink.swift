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

    func add(_ peer: PairedDevice) throws {
        try store(known + [peer])
        selected = peer.id
    }

    func remove(_ peer: PairedDevice) throws {
        if destination == peer.id { sendingLink?.close() }
        if filePeer == peer.id { fileLink?.close() }
        try PairVault.erase(peer.id)
        try store(known.filter { $0.id != peer.id })
        if selected == peer.id { selected = nil }
        try TransferDesk.shared.revoke(peer.id)
    }

    @Published private(set) var filePeer: UUID?
    private var fileLink: PairStream?

    func transfer(_ jobs: [FileJob], with peer: PairedDevice) {
        guard known.contains(peer), filePeer == nil, !sending else { issue = transferText("unknown"); return }
        filePeer = peer.id
        Task {
            defer { filePeer = nil }
            do {
                if jobs.isEmpty {
                    let remote = try await communicate(nil, peer: peer)
                    for job in remote where job.state == .done {
                        _ = try await communicate(job, peer: peer)
                    }
                } else {
                    for job in jobs {
                        _ = try await communicate(job, peer: peer)
                    }
                }
            } catch { if known.contains(peer) { issue = transferMessage(error) } }
        }
    }

    private func communicate(_ job: FileJob?, peer: PairedDevice) async throws -> [FileJob] {
        guard known.contains(peer) else { throw PairFailure.expired }
        let connection = try await PairStream.connect(name: peer.serviceName, pin: .fingerprint(peer.fingerprint))
        fileLink = connection
        defer { fileLink = nil; connection.close() }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            connection.close()
        }
        defer { timeout.cancel() }
        let proof = try connection.reconnectProof(secret: PairVault.load(peer.id))
        try await connection.send(PairEvent.proof(proof))
        guard case .ready = try await connection.receive(PairEvent.self), known.contains(peer)
        else { throw PairFailure.unexpected }
        let desk = TransferDesk.shared
        if let job {
            timeout.cancel()
            try await desk.request(job, peer: peer.id, link: connection)
            return []
        }
        return try await desk.refresh(peer: peer.id, link: connection)
    }

    func copy(_ row: Record, to peer: PairedDevice) async {
        guard filePeer == nil else { issue = transferText("unknown"); return }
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
    @State private var expected: ServerPin?
    @State private var nearby: [NearbyMac] = []
    @State private var browseError: PairFailure?
    @State private var refresh = 0
    @State private var stillSearching = false
    @State private var attempt: UUID?
    @State private var dialing: Task<Void, Never>?
    @State private var foundMac = false
    @State private var waiting = false

    @State private var manual = false
    @State private var requesting = false
    @FocusState private var typing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @Environment(\.colorScheme) private var scheme
    @AppStorage("settingsAccent") private var accent = MobileAccent.orange

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 22) {
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.circle")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if let comparison {
                        confirmation(comparison)
                    } else if attempt != nil {
                        PairArt(accent: accent, activity: foundMac ? .connecting : .finding)
                        Text(LocalizedStringKey(foundMac ? "pair.connecting" : "pair.finding"))
                            .font(.headline).contentTransition(.opacity)
                    } else if manual {
                        manualEntry
                    } else if scanning {
                        scanEntry
                    } else {
                        introduction
                    }
                }
                .multilineTextAlignment(.center).padding(.horizontal, 24).padding(.vertical, 22)
                .frame(maxWidth: 480).frame(maxWidth: .infinity)
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: manual)
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: scanning)
                .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: comparison)
            }
            .scrollBounceBehavior(.basedOnSize)
            .navigationTitle(LocalizedStringKey(comparison == nil ? "pair" : "pair.confirm"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if manual || scanning || attempt != nil {
                        Button("back", systemImage: "chevron.backward") {
                            cancel()
                            typing = false
                            scanning = false
                            manual = false
                            digits = ""
                            issue = nil
                        }.tint(.primary)
                    } else {
                        Button("cancel", systemImage: "xmark") { dismiss() }.tint(.primary)
                    }
                }
            }
        }
        .tint(accent.ink(scheme))
        .sensoryFeedback(.selection, trigger: comparison) { _, code in code != nil }
        .onDisappear { cancel() }
        .task(id: attempt) {
            guard let token = attempt else { return }
            do { try await Task.sleep(for: .seconds(120)) } catch { return }
            if attempt == token { cancel(); issue = String(localized: "pair.expired") }
        }
    }

    private var introduction: some View {
        VStack(spacing: 20) {
            PairArt(accent: accent, activity: nearby.isEmpty && browseError == nil ? .finding : .idle)
            if let browseError {
                Text(LocalizedStringKey(browseError == .localAccessDenied ? "pair.denied" : "pair.discoveryFailed"))
                    .foregroundStyle(.secondary).font(.callout)
                if browseError == .localAccessDenied {
                    Button("settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }.memoGlass()
                } else {
                    Button("retry") { refresh += 1 }.memoGlass()
                }
            } else if nearby.isEmpty {
                Text(LocalizedStringKey(stillSearching ? "pair.listening" : "pair.finding"))
                    .font(.title3.bold())
                    .task(id: phase) {
                        stillSearching = false
                        guard phase == .active else { return }
                        do { try await Task.sleep(for: .seconds(15)) } catch { return }
                        stillSearching = true
                    }
            } else {
                Text("pair.nearby").font(.title3.bold())
                VStack(spacing: 10) {
                    ForEach(nearby) { mac in
                        Button {
                            issue = nil
                            if let offer = mac.offer {
                                begin(.nearby(offer), name: mac.name, selected: mac)
                            } else {
                                digits = ""
                                manual = true
                            }
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "laptopcomputer").font(.title2).foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: mac.displayName).font(.headline.monospacedDigit())
                                    Text(LocalizedStringKey(mac.offer == nil ? "pair.manual" : "pair.compare.hint"))
                                        .font(.subheadline).foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.secondary)
                            }.multilineTextAlignment(.leading).padding(18).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                            .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 22))
                    }
                }
            }
            if nearby.isEmpty && browseError == nil {
                VStack(alignment: .leading, spacing: 18) {
                    instruction("wifi", "pair.network")
                    Divider().padding(.leading, 42)
                    instruction("laptopcomputer", "pair.hint")
                }.padding(20).multilineTextAlignment(.leading)
                    .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 24))
            }
            if DataScannerViewController.isSupported {
                Button { requestCamera() } label: {
                    if requesting && !reduceMotion {
                        ProgressView().frame(minWidth: 202, minHeight: 50)
                            .accessibilityLabel(Text("pair.scan"))
                    } else {
                        label("pair.scan", "qrcode.viewfinder")
                    }
                }.disabled(requesting).memoGlass().padding(.top, 12)
            }
            manualButton
        }
        .task(id: phase == .active ? refresh : nil) {
            nearby = []
            browseError = nil
            guard phase == .active else { return }
            do {
                try await NearbyMac.browse { devices in
                    await MainActor.run {
                        guard !Task.isCancelled else { return }
                        nearby = devices
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                nearby = []
                browseError = error as? PairFailure ?? .discoveryFailed
            }
        }
        .onDisappear { nearby = [] }
    }

    private func instruction(_ icon: String, _ title: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 28)
            Text(title).font(.callout).lineSpacing(4).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func label(_ title: LocalizedStringKey, _ icon: String) -> some View {
        Label(title, systemImage: icon).font(.headline).padding(.horizontal, 26)
            .frame(minWidth: 202, minHeight: 50).contentShape(Capsule())
    }

    private var manualButton: some View {
        Button {
            scanning = false
            manual = true
            issue = nil
        } label: { label("pair.manual", "keyboard") }
            .foregroundStyle(.primary)
            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
    }

    private var scanEntry: some View {
        VStack(spacing: 18) {
            Text("pair.scan.title").font(.title2.bold())
            Text("pair.hint").foregroundStyle(.secondary).font(.subheadline).lineSpacing(4)
            Viewfinder(accent: accent) {
                if phase == .active {
                    Scanner(onCode: scan, onError: { _ in cameraFailed() })
                }
            }.frame(maxWidth: 338).padding(.vertical, 8)
            Text("pair.aim").font(.subheadline).foregroundStyle(.secondary)
            manualButton.padding(.top, 14)
        }
    }

    private var manualEntry: some View {
        VStack(spacing: 20) {
            Text("pair.manual").font(.title2.bold())
            Text("pair.below").foregroundStyle(.secondary).font(.subheadline)
            HStack(spacing: 5) {
                ForEach(0..<8, id: \.self) { index in
                    let filled = index < digits.count
                    Text(verbatim: filled ? String(digits.dropFirst(index).prefix(1)) : " ")
                        .font(.title2.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
                        .frame(maxWidth: .infinity, minHeight: 53)
                        .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 11))
                        .overlay {
                            if typing && index == min(digits.count, 7) {
                                RoundedRectangle(cornerRadius: 11).stroke(.tint, lineWidth: 1.8)
                            }
                        }.padding(.leading, index == 4 ? 6 : 0)
                }
            }
            .accessibilityHidden(true)
            .overlay {
                TextField("pair.manual", text: $digits, prompt: Text(verbatim: ""))
                    .focused($typing).keyboardType(.numberPad).foregroundStyle(.clear).tint(.clear)
                    .frame(height: 54).contentShape(Rectangle())
                    .onChange(of: digits) { _, value in
                        let numeric = value.filter { $0.isASCII && $0.isNumber }
                        digits = String(numeric.prefix(8))
                    }
            }.padding(.vertical, 14)
            Button { begin(.inviteCode(digits), name: PairInvitation.service(for: digits)) } label: {
                label("pair.connect", "arrow.right")
            }.disabled(digits.count != 8).memoGlass()
            if DataScannerViewController.isSupported {
                Button { requestCamera() } label: { label("pair.scan", "qrcode.viewfinder") }
                    .buttonStyle(.plain).background(Color(uiColor: .tertiarySystemFill), in: Capsule())
            }
        }.onAppear { typing = true }
    }

    private func confirmation(_ code: String) -> some View {
        VStack(spacing: 22) {
            PairArt(accent: accent, activity: waiting ? .waiting : .idle)
            Text("pair.compare").font(.headline)
            HStack(spacing: 14) {
                Text(verbatim: String(code.prefix(3)))
                Text(verbatim: String(code.suffix(3)))
            }.font(.largeTitle.bold().monospacedDigit()).tracking(4)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, 24).padding(.vertical, 18)
                .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 22))
            if waiting { Text("pair.wait").font(.headline).foregroundStyle(.tint).frame(minHeight: 50) }
            else {
                Button { confirm() } label: { label("pair.match", "checkmark") }.memoGlass()
            }
            Button("cancel") { cancel(); dismiss() }.frame(minHeight: 44).foregroundStyle(.primary)
        }
    }

    private func requestCamera() {
        guard !requesting, attempt == nil else { return }
        requesting = true
        Task {
            defer { requesting = false }
            let authorized = await AVCaptureDevice.requestAccess(for: .video)
            guard attempt == nil else { return }
            if authorized, DataScannerViewController.isAvailable {
                issue = nil
                typing = false
                manual = false
                scanning = true
            } else { cameraFailed() }
        }
    }

    private func cameraFailed() {
        scanning = false
        manual = true
        issue = String(localized: "pair.camera")
    }

    private func cancel() {
        attempt = nil
        dialing?.cancel()
        dialing = nil
        foundMac = false
        expected = nil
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
        begin(.fingerprint(invite.fingerprint), name: invite.serviceName)
    }

    private func begin(_ pin: ServerPin, name: String, selected: NearbyMac? = nil) {
        guard attempt == nil else { return }
        let token = UUID()
        typing = false
        attempt = token
        expected = pin
        foundMac = selected != nil
        scanning = false
        issue = nil
        dialing = Task {
            do {
                let connection: PairStream
                if let selected {
                    connection = try await PairStream.connect(endpoint: selected.endpoint, pin: pin)
                } else {
                    connection = try await PairStream.connect(name: name, pin: pin) {
                        await MainActor.run { if attempt == token { foundMac = true } }
                    }
                }
                guard attempt == token else { connection.close(); return }
                stream = connection
                comparison = try connection.comparisonCode()
            } catch {
                guard attempt == token else { return }
                let message: String
                switch error {
                case PairFailure.localAccessDenied: message = String(localized: "pair.denied")
                case PairFailure.notFound: message = String(localized: "pair.notFound")
                case PairFailure.discoveryFailed: message = String(localized: "pair.discoveryFailed")
                default: message = String(localized: "pair.handshake")
                }
                cancel()
                issue = message
            }
        }
    }

    private func confirm() {
        guard let stream, let expected, let token = attempt, !waiting else { return }
        waiting = true
        Task {
            do {
                try await stream.pairPhone(name: UIDevice.current.model, pin: expected,
                                           current: { attempt == token }, publish: link.add)
                cancel()
                dismiss()
            } catch {
                guard attempt == token else { return }
                cancel()
                let failure = error as NSError
                if failure.domain == NSOSStatusErrorDomain {
                    issue = String(format: String(localized: "pair.storage"), failure.code)
                } else if case PairFailure.unexpected = error {
                    issue = String(localized: "pair.mismatch")
                } else {
                    issue = String(localized: "pair.failed")
                }
            }
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    let onError: (String) -> Void

    @MainActor final class Delegate: NSObject, DataScannerViewControllerDelegate {
        let read: (String) -> Void
        let failed: (String) -> Void
        init(_ read: @escaping (String) -> Void, failed: @escaping (String) -> Void) {
            self.read = read
            self.failed = failed
        }
        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            failed(error.localizedDescription)
        }
        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in addedItems {
                if let value = barcode.payloadStringValue { read(value); return }
            }
        }
    }

    func makeCoordinator() -> Delegate { Delegate(onCode, failed: onError) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let camera = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isGuidanceEnabled: false)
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
