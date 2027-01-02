import SwiftUI
import Network

@MainActor func transferText(_ key: String) -> String {
    #if os(macOS)
    L10n.tr("files." + key)
    #else
    NSLocalizedString("files." + key, comment: "")
    #endif
}

@MainActor func transferMessage(_ error: Error) -> String {
    if let fault = error as? TransferFault {
        return transferText(fault == .changedSource ? "changed" : "invalid")
    }
    if error is NWError || error is PairFailure { return transferText("offline") }
    if error is CancellationError { return transferText("unknown") }
    return error.localizedDescription
}

struct FileJobRow: View {
    @ObservedObject private var desk = TransferDesk.shared
    let job: FileJob
    let accept: () -> Void
    let resume: () -> Void
    let report: (String) -> Void
    private var count: UInt64? { desk.progress[job.id] }
    private var finished: Bool { job.state == .done || job.state == .declined || job.state == .cancelled }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: job.outgoing ? "arrow.up.right" : "arrow.down.left")
                .font(.headline).foregroundStyle(.tint)
                .frame(width: 36, height: 36)
                .background(.tint.opacity(0.1), in: Circle())
                .accessibilityLabel(transferText(job.outgoing ? "choose" : "accept"))
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: job.offer.name).font(.body.weight(.medium)).lineLimit(2).truncationMode(.middle)
                if let count, !finished {
                    ProgressView(value: Double(count), total: Double(max(1, job.offer.size)))
                    Text(count == job.offer.size ? transferText("verify") : size(count) + " / " + size(job.offer.size))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text(size(job.offer.size) + " · " + transferText(status))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let issue = desk.issues[job.id], !finished {
                    Text(issue).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if !finished {
                if !job.outgoing && job.state == .waiting {
                    control("decline", "xmark") { change(.declined) }
                    control("accept", "folder.badge.plus", accept)
                } else if count != nil {
                    control("pause", "pause.fill") { change(.paused) }
                } else {
                    #if os(macOS)
                    if job.state == .paused {
                        control("resume", "play.fill") { change(.ready) }
                    } else {
                        control("pause", "pause.fill") { change(.paused) }
                    }
                    #else
                    control("resume", "play.fill", resume)
                    #endif
                }
            }
        }.padding(.vertical, 6)
            .contextMenu {
                if count == nil && !finished {
                    Button(role: .destructive) { change(.cancelled) } label: {
                        Label(transferText("cancel"), systemImage: "xmark.circle")
                    }
                }
            }
    }

    private var status: String {
        if job.state == .waiting && job.outgoing { return "ready" }
        if job.state == .ready && !job.outgoing { return "waiting" }
        return job.state.rawValue
    }

    private func size(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func change(_ state: FileJob.State) {
        do { try desk.set(state, for: job) }
        catch { report(transferMessage(error)) }
    }

    private func control(_ key: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.medium))
                .foregroundStyle(key == "decline" ? AnyShapeStyle(.secondary) : AnyShapeStyle(.tint))
                .frame(width: 34, height: 34)
                .background(.quaternary.opacity(0.65), in: Circle())
                .frame(width: 44, height: 44).contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(transferText(key)).help(transferText(key))
    }
}
