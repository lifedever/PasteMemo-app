import SwiftUI

extension Record {
    var sourceTitle: String {
        if let sourceApp, !sourceApp.isEmpty { return sourceApp }
        switch source {
        case "share": return String(localized: "source.share")
        case "shortcut": return String(localized: "shortcut")
        case "paste": return String(localized: "source.paste")
        case "files": return String(localized: "source.files")
        case "local": return "PasteMemo"
        default: return String(localized: "other")
        }
    }
}

struct RecordDetails: View {
    @AppStorage("settingsAccent") private var accent = MobileAccent.orange
    let row: Record
    let copied: Bool
    @ObservedObject var devices: ComputerLink
    let copy: () -> Void
    let pin: () -> Void
    let edit: (Bool) -> Void
    let cancelSend: () -> Void
    let setSource: (String) -> Void
    @State private var sourceName = ""
    @State private var editingSource = false
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var editable: Bool { row.kind == "text" || row.kind == "link" }
    private var title: LocalizedStringKey { LocalizedStringKey(row.phrase ? "phrase" : row.kind) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                content
                actions
                VStack(spacing: 0) {
                    Button {
                        sourceName = row.sourceApp ?? ""
                        editingSource = true
                    } label: {
                        HStack(spacing: 8) {
                            meta("source", "square.stack", row.sourceTitle)
                            Image(systemName: "chevron.forward").font(.caption).foregroundStyle(.tertiary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider().padding(.leading, 34)
                    meta("created", "clock", row.created.formatted(date: .abbreviated, time: .shortened))
                    if !row.group.isEmpty {
                        Divider().padding(.leading, 34)
                        meta("group", "folder", row.group)
                    }
                    if row.localOnly {
                        Divider().padding(.leading, 34)
                        meta("privacy", "lock", String(localized: "private.item"))
                    }
                    if let peer = devices.current {
                        Divider().padding(.leading, 34)
                        meta("devices.space", "laptopcomputer", peer.name)
                    }
                }.padding(.horizontal, 17)
                    .background(Color(uiColor: .secondarySystemBackground), in: .rect(cornerRadius: 22))
                if row.kind == "file" && row.bookmark == nil {
                    Text("file.reselect").font(.footnote).foregroundStyle(.secondary)
                }
                if devices.sent == row.id {
                    Label("pair.sent", systemImage: "checkmark.circle.fill").foregroundStyle(.tint)
                }
            }.frame(maxWidth: 600, alignment: .leading).padding(.horizontal, 22).padding(.vertical, 20)
                .frame(maxWidth: .infinity)
        }
        .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(action: pin) {
                    Label(LocalizedStringKey(row.pinned ? "unpin" : "pin"), systemImage: row.pinned ? "pin.fill" : "pin")
                        .foregroundStyle(row.pinned ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                }
                if let data = row.image, let image = UIImage(data: data) {
                    ShareLink(item: Image(uiImage: image), preview: SharePreview(row.text, image: Image(uiImage: image)))
                } else if row.kind != "file" { ShareLink(item: row.text) }
                Menu {
                    if editable {
                        Button("edit", systemImage: "pencil") { edit(row.phrase) }
                        if !row.phrase { Button("make.phrase", systemImage: "keyboard") { edit(true) } }
                    }
                    Button("source.edit", systemImage: "square.stack") {
                        sourceName = row.sourceApp ?? ""
                        editingSource = true
                    }
                    if row.waitingToSend {
                        Button("cancel.send", systemImage: "xmark.circle", role: .destructive, action: cancelSend)
                    }
                } label: { Label("more", systemImage: "ellipsis") }
            }
        }
        .alert("source.edit", isPresented: $editingSource) {
            TextField("source.placeholder", text: $sourceName)
            Button("cancel", role: .cancel) {}
            Button("save") { setSource(sourceName.trimmingCharacters(in: .whitespacesAndNewlines)) }
        } message: { Text("source.help") }
    }

    @ViewBuilder private var content: some View {
        if let data = row.image, let image = UIImage(data: data) {
            Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 420)
                .clipShape(.rect(cornerRadius: 18)).accessibilityLabel(row.text)
        } else if row.kind == "file" {
            VStack(spacing: 16) {
                Image(systemName: "doc.fill").font(.system(size: 64)).foregroundStyle(accent.color.gradient)
                Text(row.text).font(.headline).multilineTextAlignment(.center).textSelection(.enabled)
            }.frame(maxWidth: .infinity).padding(.vertical, 22)
        } else {
            Text(row.text).font(.title3).lineSpacing(7).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        }
    }

    private var actions: some View {
        let peers = devices.known.filter { row.deviceID == nil || $0.id == row.deviceID }
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button(action: copy) {
                chip(copied ? "copied" : row.kind == "file" ? "copy.name" : "copy",
                     copied ? "checkmark" : "square.on.square")
                    .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: copied)
            }
            if row.kind == "file", let bookmark = row.bookmark, !peers.isEmpty, !row.localOnly {
                Menu {
                    ForEach(peers) { peer in
                        Button(peer.name + " · " + peer.shortID) {
                            do {
                                var stale = false
                                let url = try URL(resolvingBookmarkData: bookmark, options: .withoutUI,
                                                  bookmarkDataIsStale: &stale)
                                guard !stale else { throw CocoaError(.fileReadNoPermission) }
                                let jobs = try TransferDesk.shared.send([url], to: peer.id)
                                if row.waitingToSend { cancelSend() }
                                devices.transfer(jobs, with: peer)
                            } catch { devices.issue = transferMessage(error) }
                        }
                    }
                } label: { chip("send.files", "square.and.arrow.up") }
                    .disabled(devices.filePeer != nil || devices.sending)
            }
            if editable {
                if !peers.isEmpty && !row.localOnly && !MobilePrivacy.excluded(row.text) {
                    Menu {
                        ForEach(peers) { peer in
                            Button(peer.name + " · " + peer.shortID) { Task { await devices.copy(row, to: peer) } }
                        }
                    } label: { chip("pair.send", "laptopcomputer") }.disabled(devices.sending || devices.filePeer != nil)
                } else {
                    Button { edit(row.phrase) } label: { chip("edit", "pencil") }
                }
            }
        }.buttonStyle(.plain)
    }

    private func chip(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.tint)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            Text(title)
        }.font(.callout.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 46)
            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
    }

    private func meta(_ label: LocalizedStringKey, _ symbol: String, _ value: String) -> some View {
        LabeledContent {
            Text(value).multilineTextAlignment(.trailing).foregroundStyle(.secondary)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 22)
                Text(label)
            }
        }.font(.subheadline).padding(.vertical, 13).frame(minHeight: 50)
    }
}
