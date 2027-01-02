import SwiftUI
import CryptoKit
import Network
import CoreImage.CIFilterBuiltins

@MainActor final class PhoneLink: ObservableObject {
    static let shared = PhoneLink()
    private struct Keys: Codable {
        let identity: PairIdentity
        let secret: Data
    }
    private let storage = "pasteMemo.pairedPhones"
    @Published private(set) var devices: [PairedDevice] = []
    @Published private(set) var invitation: PairInvitation?
    @Published private(set) var comparison: String?
    @Published var problem: String?
    private var pending: PairStream?
    private var inviteListener: NWListener?
    private var generation = UUID()
    private var expiry: Task<Void, Never>?
    private var listeners = [UUID: NWListener]()
    private var active = [UUID: PairStream]()
    private var approval: CheckedContinuation<Bool, Never>?

    func resume() {
        do {
            if let data = UserDefaults.standard.data(forKey: storage) {
                devices = try JSONDecoder().decode([PairedDevice].self, from: data)
            }
            for device in devices where listeners[device.id] == nil {
                do {
                    let keys = try JSONDecoder().decode(Keys.self, from: PairVault.load(device.id))
                    try listen(device, keys)
                } catch { problem = error.localizedDescription }
            }
        } catch { problem = error.localizedDescription }
    }

    private func update(_ list: [PairedDevice]) throws {
        UserDefaults.standard.set(try JSONEncoder().encode(list), forKey: storage)
        devices = list
    }

    func remove(_ device: PairedDevice) {
        do {
            listeners.removeValue(forKey: device.id)?.cancel()
            active.removeValue(forKey: device.id)?.close()
            try PairVault.erase(device.id)
            try update(devices.filter { $0.id != device.id })
        } catch { problem = error.localizedDescription }
    }

    func cancel() {
        generation = UUID()
        expiry?.cancel()
        expiry = nil
        inviteListener?.cancel()
        inviteListener = nil
        pending?.close()
        pending = nil
        invitation = nil
        comparison = nil
        approve(false)
    }

    func approve(_ accepted: Bool) {
        let waiting = approval
        approval = nil
        waiting?.resume(returning: accepted)
    }

    func invite() {
        cancel()
        problem = nil
        do {
            let token = generation
            let identity = try PairIdentity()
            let invite = PairInvitation(identity.fingerprint)
            let listener = try NWListener(using: PairStream.server(identity: identity.identity()))
            listener.service = NWListener.Service(name: invite.serviceName, type: PairStream.service)
            listener.service?.noAutoRename = true
            listener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor in
                    guard let self, self.generation == token else { return }
                    if case .ready = state { self.invitation = invite }
                    if case .failed(let error) = state { self.problem = error.localizedDescription; self.cancel() }
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    guard let self, self.generation == token, self.pending == nil else { connection.cancel(); return }
                    let stream = PairStream(connection)
                    self.pending = stream
                    do {
                        try await stream.start()
                        guard self.generation == token else { return }
                        let peer = PairedDevice(id: UUID(), name: Host.current().localizedName ?? "Mac",
                                                fingerprint: identity.fingerprint)
                        // Only exchange identity details after both people confirmed the channel.
                        self.comparison = try stream.comparisonCode()
                        let ok = await withCheckedContinuation { self.approval = $0 }
                        guard self.generation == token, ok else { if self.generation == token { self.cancel() }; return }
                        guard case .hello(let name) = try await stream.receive(PairEvent.self),
                              self.generation == token else { throw PairFailure.expired }
                        let phone = PairedDevice(id: peer.id, name: name, fingerprint: peer.fingerprint)
                        let keys = Keys(identity: identity, secret: try stream.pairingSecret())
                        try PairVault.save(JSONEncoder().encode(keys), for: peer.id)
                        do {
                            try self.listen(phone, keys)
                            try self.update(self.devices + [phone])
                            try await stream.send(PairEvent.welcome(peer))
                        } catch {
                            self.remove(phone)
                            throw error
                        }
                        if self.generation == token { self.cancel() }
                    } catch {
                        guard self.generation == token else { return }
                        self.problem = error.localizedDescription
                        self.cancel()
                    }
                }
            }
            inviteListener = listener
            listener.start(queue: .main)
            expiry = Task {
                do { try await Task.sleep(for: .seconds(120)) } catch { return }
                if generation == token { cancel(); problem = L10n.tr("devices.expired") }
            }
        } catch { problem = error.localizedDescription }
    }

    private func listen(_ peer: PairedDevice, _ keys: Keys) throws {
        let listener = try NWListener(using: PairStream.server(identity: keys.identity.identity()))
        listener.service = NWListener.Service(name: peer.serviceName, type: PairStream.service)
        listener.service?.noAutoRename = true
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            if case .failed(let error) = state {
                Task { @MainActor in
                    guard let self, listener != nil, self.listeners[peer.id] === listener else { return }
                    self.listeners[peer.id] = nil
                    self.problem = error.localizedDescription
                }
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            Task { @MainActor in
                guard let self, listener != nil, self.listeners[peer.id] === listener, self.devices.contains(peer) else { connection.cancel(); return }
                let link = PairStream(connection)
                let deadline = Task {
                    do { try await Task.sleep(for: .seconds(20)) } catch { return }
                    link.close()
                }
                defer {
                    deadline.cancel()
                    if self.active[peer.id] === link { self.active[peer.id] = nil }
                    link.close()
                }
                do {
                    try await link.start()
                    guard case .proof(let data) = try await link.receive(PairEvent.self) else { return }
                    try link.verify(data, secret: keys.secret)
                    guard self.devices.contains(peer), listener != nil, self.listeners[peer.id] === listener else { return }
                    guard self.active[peer.id] == nil else { try await link.send(PairEvent.refused); return }
                    self.active[peer.id] = link
                    try await link.send(PairEvent.ready)
                    let request = try await link.receive(PairEvent.self)
                    guard self.devices.contains(peer), self.active[peer.id] === link else { return }
                    if case let .copy(id, text, automatic) = request,
                       !MobilePrivacy.excluded(text), !text.isEmpty,
                       !automatic || UserDefaults.standard.bool(forKey: Self.copyKey(peer)) {
                        let item = ClipItem(content: text)
                        ClipboardManager.shared.writeToPasteboard(item)
                        guard NSPasteboard.general.string(forType: .string) == text else { throw PairFailure.unexpected }
                        try await link.send(PairEvent.copied(id))
                    } else { try await link.send(PairEvent.refused) }
                } catch {
                    if self.active[peer.id] === link { self.problem = error.localizedDescription }
                }
            }
        }
        self.listeners[peer.id] = listener
        listener.start(queue: .main)
    }

    static func copyKey(_ device: PairedDevice) -> String { "devices.autoCopy." + device.id.uuidString }
}

struct PhoneLinkSettings: View {
    @ObservedObject private var link = PhoneLink.shared
    @State private var removing: PairedDevice?

    var body: some View {
        SettingsGroup(L10n.tr("devices.title")) {
            HStack {
                Label(L10n.tr("devices.phone"), systemImage: "iphone")
                Spacer()
                Button(L10n.tr("devices.pair")) { link.invite() }
                    .disabled(link.invitation != nil)
            }
            if let invite = link.invitation {
                VStack(spacing: 12) {
                    if let code = link.comparison {
                        Text(L10n.tr("devices.compare"))
                        Text(verbatim: code).font(.title.monospacedDigit())
                    } else {
                        let filter = CIFilter.qrCodeGenerator()
                        let image = qr(invite, filter)
                        if let image {
                            Image(nsImage: image).interpolation(.none).resizable()
                                .frame(width: 162, height: 162).padding(14).background(.white, in: .rect(cornerRadius: 14))
                        }
                        Text(L10n.tr("devices.scan"))
                        Text(verbatim: invite.digits).font(.title2.monospacedDigit())
                    }
                    HStack {
                        Button(L10n.tr("devices.cancel")) { link.cancel() }
                        if link.comparison != nil {
                            Button(L10n.tr("devices.confirm")) { link.approve(true) }
                        }
                    }
                }.frame(maxWidth: .infinity).padding(.vertical)
            }
            ForEach(link.devices) { device in
                HStack {
                    Text(verbatim: device.name + " · " + device.shortID)
                    Spacer()
                    Button(L10n.tr("devices.remove")) { removing = device }
                }
            }
            if let message = link.problem { Text(message).foregroundStyle(.secondary) }
        }
        .onDisappear { link.cancel() }
        .alert(L10n.tr("devices.remove"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { device in
            Button(L10n.tr("devices.remove"), role: .destructive) { link.remove(device) }
            Button(L10n.tr("devices.cancel"), role: .cancel) {}
        } message: { device in Text(verbatim: device.name + " · " + device.shortID) }
    }

    private func qr(_ invite: PairInvitation, _ filter: any CIQRCodeGenerator) -> NSImage? {
        filter.message = Data(invite.payload.utf8)
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
}
