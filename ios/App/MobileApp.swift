import SwiftUI
import SwiftData
import UniformTypeIdentifiers

@main struct MobileApp: App {
    var body: some Scene {
        WindowGroup {
            switch Library.container {
            case .success(let container): Home().modelContainer(container)
            case .failure(let error):
                ContentUnavailableView("store.failure", systemImage: "exclamationmark.triangle",
                                       description: Text(error.localizedDescription))
            }
        }
    }
}

private enum SectionID: String, CaseIterable {
    case history, favorites, transfer
    var icon: String {
        switch self {
        case .history: "doc.on.clipboard"
        case .favorites: "star"
        case .transfer: "arrow.up.arrow.down"
        }
    }
}

private struct Draft: Identifiable {
    let id = UUID()
    var record: Record?
    var text = ""
    var group = ""
    var phrase = false
    var showInKeyboard = false
}

private struct Home: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @Query(sort: \Record.created, order: .reverse) private var records: [Record]
    @State private var tab = SectionID.history
    @State private var settings = false
    @State private var error: String?
    @State private var draft: Draft?
    @State private var picking = false
    @State private var phrases = false
    @State private var search = ""
    @State private var group = ""
    @State private var filter = ""
    @State private var source = ""
    @State private var today = false
    @State private var oldest = false
    @State private var keyboardIssue: String?
    @State private var inboxIssue: String?

    var body: some View {
        TabView(selection: $tab) {
            ForEach(SectionID.allCases, id: \.self) { page in
                NavigationStack {
                    list(page)
                        .navigationTitle(LocalizedStringKey(page.rawValue))
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("settings", systemImage: "gearshape") { settings = true }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("add", systemImage: "plus") {
                                    if page == .transfer { picking = true }
                                    else { draft = Draft(phrase: page == .favorites) }
                                }
                            }
                        }
                }
                .tabItem { Label(LocalizedStringKey(page.rawValue), systemImage: page.icon) }
                .tag(page)
            }
        }
        .onChange(of: phase, initial: true) { _, current in
            if current == .active { reload() }
        }
        .onChange(of: tab) { _, _ in search = ""; filter = ""; source = ""; group = ""; today = false }
        .sheet(item: $draft) { value in Editor(draft: value, save: save) }
        .sheet(isPresented: $settings) { preferences }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            attempt {
                for url in try result.get() {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let bookmark = try url.bookmarkData(options: .minimalBookmark)
                    let record = Record(url.lastPathComponent, kind: "file")
                    record.bookmark = bookmark
                    record.waitingToSend = true
                    context.insert(record)
                    try Library.save(context)
                }
            }
        }
        .alert("error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("ok") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func reload() {
        do { try Library.importShares(context); inboxIssue = nil }
        catch { inboxIssue = error.localizedDescription }
        do { try Library.refreshKeyboard(context); keyboardIssue = nil }
        catch { keyboardIssue = error.localizedDescription }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { self.error = error.localizedDescription }
    }

    private func save(_ value: Draft) {
        let row = value.record ?? Record(value.text)
        draft = nil
        attempt {
            try Library.change(row, in: context) {
                if value.record == nil { context.insert(row) }
                row.text = value.text
                row.group = value.group
                row.phrase = value.phrase
                row.onKeyboard = value.phrase && value.showInKeyboard
            }
            if value.phrase { phrases = true; tab = .favorites }
        }
    }

    private func visible(_ page: SectionID) -> [Record] {
        records.filter { row in
            switch page {
            case .history: if row.phrase { return false }
            case .favorites: if phrases ? !row.phrase : !row.favorite { return false }
            case .transfer: return row.waitingToSend
            }
            return (search.isEmpty || row.text.localizedCaseInsensitiveContains(search) || row.group.localizedCaseInsensitiveContains(search))
                && (group.isEmpty || row.group == group) && (filter.isEmpty || row.kind == filter)
                && (source.isEmpty || row.source == source) && (!today || Calendar.current.isDateInToday(row.created))
        }.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            return oldest ? a.created < b.created : a.created > b.created
        }
    }

    private func list(_ page: SectionID) -> some View {
        let rows = visible(page)
        return List {
            if page == .favorites {
                Picker("favorites", selection: $phrases) {
                    Text("favorites").tag(false)
                    Text("phrases").tag(true)
                }.pickerStyle(.segmented)
            }
            if page == .transfer {
                Button("select.files", systemImage: "folder.badge.plus") { picking = true }
                Text("transfer.offline").font(.footnote).foregroundStyle(.secondary)
            } else {
                HStack {
                    PasteButton(payloadType: String.self) { values in
                        if let first = values.first { draft = Draft(text: first, phrase: page == .favorites) }
                    }
                    Spacer()
                    filters
                }
            }
            if rows.isEmpty {
                ContentUnavailableView(LocalizedStringKey(page.rawValue + ".empty"), systemImage: page.icon)
            }
            ForEach(rows) { row in
                NavigationLink {
                    detail(row)
                } label: {
                    HStack {
                        Image(systemName: row.phrase ? "text.quote" : row.kind == "file" ? "doc" : row.kind == "image" ? "photo" : "text.alignleft")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading) {
                            Text(row.text).lineLimit(2)
                            HStack {
                                if row.pinned { Image(systemName: "pin.fill") }
                                if row.favorite { Image(systemName: "star.fill") }
                                if !row.group.isEmpty { Text(row.group) }
                                Text(row.created, style: .relative)
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .swipeActions {
                    Button("delete", role: .destructive) {
                        attempt { try Library.change(row, in: context) { context.delete(row) } }
                    }
                }
            }
        }.searchable(text: $search)
    }

    private var filters: some View {
        Menu {
            Picker("type", selection: $filter) {
                Text("all").tag("")
                ForEach(["text","link","image","file"], id: \.self) { Text(LocalizedStringKey($0)).tag($0) }
            }
            Picker("source", selection: $source) {
                Text("all").tag("")
                ForEach(["local","share","shortcut"], id: \.self) { Text(LocalizedStringKey($0)).tag($0) }
            }
            Picker("group", selection: $group) {
                Text("all").tag("")
                ForEach(Set(records.map(\.group)).subtracting([""]).sorted(), id: \.self) { Text($0).tag($0) }
            }
            Toggle("today", isOn: $today)
            Toggle("oldest", isOn: $oldest)
        } label: { Label("filter", systemImage: "line.3.horizontal.decrease.circle") }
    }

    private func detail(_ row: Record) -> some View {
        List {
            if let data = row.image, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFit()
                Button("copy") { UIPasteboard.general.image = image }
                ShareLink(item: Image(uiImage: image), preview: SharePreview(row.text, image: Image(uiImage: image)))
            } else {
                Text(row.text).textSelection(.enabled)
                Button("copy") { UIPasteboard.general.string = row.text }
                ShareLink(item: row.text)
            }
            if row.kind == "text" || row.kind == "link" {
                Button("edit") {
                    draft = Draft(record: row, text: row.text, group: row.group, phrase: row.phrase, showInKeyboard: row.onKeyboard)
                }
                if !row.phrase { Button("make.phrase") { draft = Draft(text: row.text, group: row.group, phrase: true) } }
            }
            Button(LocalizedStringKey(row.favorite ? "unfavorite" : "favorite")) {
                attempt { row.favorite.toggle(); try Library.save(context) }
            }
            Button(LocalizedStringKey(row.pinned ? "unpin" : "pin")) {
                attempt { row.pinned.toggle(); try Library.save(context) }
            }
            if row.kind == "file" && row.bookmark == nil { Text("file.reselect") }
            if row.waitingToSend {
                Button("cancel.send") { attempt { row.waitingToSend = false; try Library.save(context) } }
            }
        }
    }

    private var preferences: some View {
        NavigationStack {
            Form {
                Section("local") {
                    LabeledContent("history", value: String(records.count))
                    Text("local.privacy")
                }
                Section("phrases") {
                    Text("keyboard.help")
                    if let keyboardIssue { Text(keyboardIssue) }
                }
                if let inboxIssue { Section("share") { Text(inboxIssue) } }
                Button("retry") { reload() }
            }.navigationTitle("settings").toolbar { Button("done") { settings = false } }
        }
    }
}

private struct Editor: View {
    @State var draft: Draft
    let save: (Draft) -> Void
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Form {
                TextEditor(text: $draft.text).frame(minHeight: 150)
                TextField("group", text: $draft.group)
                if draft.phrase { Toggle("keyboard.show", isOn: $draft.showInKeyboard) }
            }
            .navigationTitle(LocalizedStringKey(draft.phrase ? "phrase" : "history"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("save") { save(draft) }
                        .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
