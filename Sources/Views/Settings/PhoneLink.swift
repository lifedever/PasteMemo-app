import SwiftUI
import UniformTypeIdentifiers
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
    @Published private(set) var approved = false
    @Published private(set) var expires: Date?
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
            try TransferDesk.shared.revoke(device.id)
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
        expires = nil
    }

    func approve(_ accepted: Bool) {
        approved = accepted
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
            expires = Date().addingTimeInterval(120)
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
                    if case .files(let command) = request {
                        deadline.cancel()
                        try await TransferDesk.shared.serve(command, peer: peer.id, link: link)
                    } else if case let .copy(id, text, automatic) = request,
                       !MobilePrivacy.excluded(text), !text.isEmpty,
                       !automatic || UserDefaults.standard.bool(forKey: Self.copyKey(peer)) {
                        let item = ClipItem(content: text)
                        ClipboardManager.shared.writeToPasteboard(item)
                        guard NSPasteboard.general.string(forType: .string) == text else { throw PairFailure.unexpected }
                        try await link.send(PairEvent.copied(id))
                    } else { try await link.send(PairEvent.refused) }
                } catch {
                    if self.active[peer.id] === link { self.problem = transferMessage(error) }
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
    @ObservedObject private var desk = TransferDesk.shared
    @State private var sendingTo: PairedDevice?
    @State private var saving: FileJob?
    @State private var removing: PairedDevice?
    @AppStorage("settingsAccent") private var accent = SettingsAccent.orange

    var body: some View {
        SettingsPage {
            pairing
            if let message = desk.storageIssue { Text(message).foregroundStyle(.secondary) }
            if let message = link.problem { Text(message).foregroundStyle(.secondary) }
            if !link.devices.isEmpty {
                SettingsGroup(L10n.tr("devices.paired")) {
                    ForEach(link.devices) { device in
                        deviceRow(device)
                        ForEach(desk.items(for: device.id)) { job in
                            FileJobRow(job: job, accept: { saving = job }, resume: {}, report: { link.problem = $0 })
                        }
                    }
                }
            }
        }
        .tint(accent.color)
        .fileImporter(isPresented: Binding(get: { sendingTo != nil }, set: { _ in }),
                      allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            defer { sendingTo = nil }
            guard let device = sendingTo, link.devices.contains(device) else { return }
            do { try desk.send(result.get(), to: device.id); link.problem = nil }
            catch { link.problem = transferMessage(error) }
        } onCancellation: { sendingTo = nil }
        .fileImporter(isPresented: Binding(get: { saving != nil }, set: { _ in }),
                      allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            defer { saving = nil }
            do {
                guard let job = saving, let folder = try result.get().first else { return }
                _ = try desk.accept(job, in: folder)
                link.problem = nil
            } catch { link.problem = transferMessage(error) }
        } onCancellation: { saving = nil }
        .onDisappear { link.cancel() }
        .alert(L10n.tr("devices.remove"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { device in
            Button(L10n.tr("devices.remove"), role: .destructive) { link.remove(device) }
            Button(L10n.tr("devices.cancel"), role: .cancel) {}
        } message: { device in Text(verbatim: device.name + " · " + device.shortID) }
    }

    private var pairing: some View {
        SettingsGroup {
            if let invite = link.invitation {
                VStack(spacing: 18) {
                    if let code = link.comparison {
                        HStack(spacing: 18) {
                            Image(systemName: "laptopcomputer")
                            Image(systemName: "arrow.left.arrow.right").font(.title3).foregroundStyle(accent.color)
                            Image(systemName: "iphone")
                        }.font(.system(size: 34)).padding(.top, 4)
                        Text(L10n.tr("devices.compare")).font(.headline)
                        Text(verbatim: String(code.prefix(3)) + "  " + String(code.suffix(3)))
                            .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                            .tracking(3)
                            .padding(.horizontal, 24).padding(.vertical, 10)
                            .background(.background, in: .rect(cornerRadius: 14))
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 28) {
                                qrView(invite)
                                manual(invite).frame(width: 210)
                            }
                            VStack(spacing: 16) {
                                qrView(invite)
                                manual(invite)
                            }
                        }
                    }
                    HStack(spacing: 12) {
                        Button(L10n.tr("devices.cancel")) { link.cancel() }
                        if link.approved { ProgressView().controlSize(.small) }
                        else if link.comparison != nil {
                            Button(L10n.tr("devices.confirm")) { link.approve(true) }
                                .buttonStyle(.borderedProminent).tint(accent.color)
                        }
                    }.controlSize(.large)
                }
                .padding(18).frame(maxWidth: .infinity)
                .background(accent.color.opacity(0.075), in: .rect(cornerRadius: 16))
            } else {
                VStack(spacing: 12) {
                    if link.devices.isEmpty {
                        HStack(spacing: 14) {
                            Image(systemName: "laptopcomputer")
                            Image(systemName: "arrow.left.arrow.right").font(.title2)
                                .foregroundStyle(accent.color)
                            Image(systemName: "iphone")
                        }
                        .font(.system(size: 42, weight: .light))
                        .accessibilityHidden(true)
                        .padding(.bottom, 6)
                    }
                    VStack(spacing: 5) {
                        Text(L10n.tr("devices.title")).font(.title3.weight(.semibold))
                        Text(L10n.tr("devices.network")).font(.callout)
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .multilineTextAlignment(.center)
                    Button { link.invite() } label: {
                        Label(L10n.tr("devices.pair"), systemImage: "qrcode")
                    }.controlSize(.large).buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, link.devices.isEmpty ? 24 : 6)
            }
        }
    }

    private func deviceRow(_ device: PairedDevice) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                deviceLabel(device).fixedSize()
                Spacer()
                deviceActions(device).fixedSize()
            }
            VStack(alignment: .leading, spacing: 10) {
                deviceLabel(device)
                deviceActions(device)
            }
        }
    }

    private func deviceLabel(_ device: PairedDevice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone").font(.title2).foregroundStyle(accent.color)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: device.name).font(.headline).lineLimit(2)
                Text(verbatim: device.shortID).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
        }
    }

    private func deviceActions(_ device: PairedDevice) -> some View {
        HStack(spacing: 8) {
            Button { sendingTo = device } label: {
                Label(transferText("choose"), systemImage: "arrow.up.doc")
            }.buttonStyle(.bordered)
            Menu {
                Button(L10n.tr("devices.remove"), role: .destructive) { removing = device }
            } label: {
                Image(systemName: "ellipsis.circle")
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel(L10n.tr("devices.remove"))
        }
    }

    @ViewBuilder private func qrView(_ invite: PairInvitation) -> some View {
        if let image = qr(invite, CIFilter.qrCodeGenerator()) {
            Image(nsImage: image).interpolation(.none).resizable()
                .frame(width: image.size.width * 4, height: image.size.height * 4)
                .padding(16).background(.white, in: .rect(cornerRadius: 16))
                .shadow(color: .black.opacity(0.08), radius: 6, y: 3)
                .accessibilityLabel(L10n.tr("devices.scan"))
        }
    }

    private func manual(_ invite: PairInvitation) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("devices.scan")).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: String(invite.digits.prefix(4)) + "  " + String(invite.digits.suffix(4)))
                .font(.system(size: 26, weight: .semibold, design: .rounded).monospacedDigit()).tracking(1)
                .lineLimit(1).minimumScaleFactor(0.7)
            if let end = link.expires {
                HStack {
                    Image(systemName: "timer")
                    Text(timerInterval: Date.now...max(end, Date.now), countsDown: true)
                        .monospacedDigit()
                }.foregroundStyle(.secondary)
            }
        }
    }

    private func qr(_ invite: PairInvitation, _ filter: any CIQRCodeGenerator) -> NSImage? {
        filter.message = Data(invite.payload.utf8)
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
