import SwiftUI
import SwiftData
import UniformTypeIdentifiers

@main struct MobileApp: App {
    @AppStorage("appearanceMode") private var theme = MobileTheme.system
    @AppStorage("settingsAccent") private var accent = MobileAccent.orange
    @Environment(\.colorScheme) private var systemScheme
    var body: some Scene {
        WindowGroup {
            switch Library.container {
            case .success(let container): Home().modelContainer(container).tint(accent.ink(theme.scheme ?? systemScheme))
                    .preferredColorScheme(theme.scheme)
            case .failure(let error):
                ContentUnavailableView("store.failure", systemImage: "exclamationmark.triangle",
                                       description: Text(error.localizedDescription))
            }
        }
    }
}

private enum SectionID: String, CaseIterable {
    case history, pinned, transfer, search
    var icon: String {
        switch self {
        case .history: "doc.on.clipboard"
        case .pinned: "pin"
        case .search: "magnifyingglass"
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
    var pinned = false
    var localOnly = false
    var showInKeyboard = false
}

private struct Home: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var phase
    @Query(sort: \Record.created, order: .reverse) private var records: [Record]
    @Query(sort: \MobileGroup.position) private var storedGroups: [MobileGroup]
    @State private var creatingGroup = false
    @State private var groupName = ""
    @State private var tab = SectionID.history
    @State private var keyboard = KeyboardAccess()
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
        navigation
        .onChange(of: phase, initial: true) { _, current in
            if current == .active { reload() }
        }
        .onChange(of: tab) { _, _ in search = ""; clearFilter(); today = false }
        .sheet(item: $draft) { value in Editor(draft: value, groups: groups, save: save) }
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
        .alert("new.group", isPresented: $creatingGroup) {
            TextField("group", text: $groupName)
            Button("cancel", role: .cancel) {}
            Button("save") {
                let name = groupName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !groups.contains(name) else { return }
                attempt {
                    context.insert(MobileGroup(name, position: storedGroups.count))
                    try Library.save(context)
                    clearFilter()
                    group = name
                }
            }
        }
        .alert("error", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("ok") { error = nil }
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private var navigation: some View {
        if #available(iOS 26.1, *) {
            let pending = records.filter { $0.deviceID == nil && $0.waitingToSend }
            tabs
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: tab != .transfer && !pending.isEmpty) {
                    Button {
                        tab = .transfer
                    } label: {
                        HStack {
                            Image(systemName: "arrow.up.circle")
                            Text("transfer.pending")
                            Text(pending.count, format: .number).monospacedDigit()
                            Spacer()
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                        }
                        .padding(.horizontal)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
        } else {
            tabs
        }
    }

    @ViewBuilder private var tabs: some View {
        if #available(iOS 18, *) {
            TabView(selection: $tab) {
                Tab("history", systemImage: SectionID.history.icon, value: .history) { screen(.history) }
                Tab("pinned", systemImage: SectionID.pinned.icon, value: .pinned) { screen(.pinned) }
                Tab("transfer", systemImage: SectionID.transfer.icon, value: .transfer) { screen(.transfer) }
                Tab("search", systemImage: SectionID.search.icon, value: .search, role: .search) { screen(.search) }
            }
        } else {
            TabView(selection: $tab) {
                ForEach(SectionID.allCases, id: \.self) { page in
                    screen(page).tabItem { Label(LocalizedStringKey(page.rawValue), systemImage: page.icon) }.tag(page)
                }
            }
        }
    }

    private func screen(_ page: SectionID) -> some View {
        NavigationStack {
            Group {
                if page == .search {
                    list(page).searchable(text: $search, prompt: "search")
                } else { list(page) }
            }
            .navigationTitle(page == .search ? String(localized: "search") : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if page != .search {
                    ToolbarItem(placement: .topBarLeading) {
                        if page == .transfer { Text("transfer").font(.headline) }
                        else { Text(UIDevice.current.userInterfaceIdiom == .pad ? LocalizedStringKey("my.pad") : LocalizedStringKey("my.phone")).font(.title3.weight(.semibold)).lineLimit(1) }
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if page == .history || page == .search { filters }
                    if page != .transfer {
                        Button("add", systemImage: "plus") {
                            draft = Draft(group: group, phrase: phrases, pinned: page == .pinned)
                        }
                    }
                    Button("settings", systemImage: "gearshape") { settings = true }
                }
            }
        }
    }

    private func clearFilter() {
        group = ""; source = ""; filter = ""; phrases = false
    }

    private var local: [Record] { records.filter { $0.deviceID == nil } }
    private var groups: [String] {
        let stored = storedGroups.filter { $0.deviceID == nil }.map(\.name)
        return stored + Set(local.map(\.group)).subtracting(stored + [""]).sorted()
    }
    private var appNames: [String] { Set(local.map { $0.sourceApp ?? "" }).sorted() }
    private let types = ["text","image","link","color","code","file","document","video","audio","archive","application"]

    private func reload() {
        do { try Library.importShares(context); inboxIssue = nil }
        catch { inboxIssue = error.localizedDescription }
        do { keyboard = try Library.options(for: nil); try Library.refreshKeyboard(context); keyboardIssue = nil }
        catch { keyboardIssue = error.localizedDescription }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { self.error = error.localizedDescription }
    }

    private func save(_ value: Draft) {
        let row = value.record ?? Record(value.text)
        attempt {
            try Library.change(row, in: context) {
                if value.record == nil { context.insert(row) }
                row.text = value.text
                row.group = value.group
                row.phrase = value.phrase
                row.localOnly = value.localOnly
                row.pinned = value.pinned
                row.onKeyboard = !value.localOnly && !MobilePrivacy.excluded(value.text) && !MobilePrivacy.excluded(value.group) && (value.phrase || value.pinned) && value.showInKeyboard
                if row.text.hasPrefix("https://") || row.text.hasPrefix("http://") { row.kind = "link" }
                else if row.kind == "link" { row.kind = "text" }
            }
            draft = nil
        }
    }

    private func visible(_ page: SectionID) -> [Record] {
        local.filter { row in
            if page == .transfer { return row.waitingToSend }
            if page == .pinned { return row.pinned }
            if phrases && !row.phrase { return false }
            if !group.isEmpty && row.group != group { return false }
            if !filter.isEmpty && row.kind != filter { return false }
            if !source.isEmpty && source != ":" + (row.sourceApp ?? "") { return false }
            if today && !Calendar.current.isDateInToday(row.created) { return false }
            return page != .search || search.isEmpty || row.text.localizedCaseInsensitiveContains(search)
                || row.group.localizedCaseInsensitiveContains(search)
        }.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            return oldest ? a.created < b.created : (a.lastUsed ?? a.created) > (b.lastUsed ?? b.created)
        }
    }

    private var selection: String? {
        if phrases { return String(localized: "phrases") }
        if !group.isEmpty { return group }
        if !filter.isEmpty { return NSLocalizedString(filter, comment: "") }
        if !source.isEmpty { return source == ":" ? String(localized: "other") : String(source.dropFirst()) }
        return nil
    }

    @ViewBuilder private func list(_ page: SectionID) -> some View {
        let rows = visible(page)
        if page == .transfer {
            List {
                Section {
                    Text("transfer.offline").foregroundStyle(.secondary)
                    Button("select.files", systemImage: "folder.badge.plus") { picking = true }
                }
                if !rows.isEmpty {
                    Section("transfer.pending") { entries(rows) }
                } else {
                    ContentUnavailableView("transfer.empty", systemImage: page.icon)
                        .listRowBackground(Color.clear)
                }
            }
        } else {
            List {
                if let selection, page != .pinned {
                    Button { clearFilter() } label: {
                        Label(selection, systemImage: "xmark.circle.fill").font(.subheadline)
                    }
                }
                if rows.isEmpty {
                    ContentUnavailableView {
                        Label(LocalizedStringKey(page.rawValue + ".empty"), systemImage: page.icon)
                    } actions: {
                        if page == .history {
                            PasteButton(payloadType: String.self) { values in
                                if let text = values.first { draft = Draft(text: text, group: group, phrase: phrases) }
                            }.buttonBorderShape(.capsule)
                        }
                    }.listRowSeparator(.hidden)
                } else if phrases && page == .history {
                    let shared = rows.filter(\.onKeyboard)
                    let others = rows.filter { !$0.onKeyboard }
                    if !shared.isEmpty { Section("keyboard.visible") { entries(shared) } }
                    if !others.isEmpty { Section("keyboard.other") { entries(others) } }
                } else { entries(rows) }
            }.listStyle(.plain)
        }
    }

    @State private var copied: UUID?

    private func entries(_ rows: [Record]) -> some View {
        ForEach(rows) { row in
            HStack(spacing: 12) {
                NavigationLink { detail(row) } label: {
                    HStack(spacing: 12) {
                        if row.image != nil || row.kind == "file" { RecordIcon(row: row).accessibilityHidden(true) }
                        VStack(alignment: .leading, spacing: 5) {
                            Text(row.text).font(.body).lineLimit(2)
                            HStack(spacing: 5) {
                                if row.pinned { Image(systemName: "pin.fill").foregroundStyle(.tint).accessibilityLabel(Text("pin")) }
                                if row.group.isEmpty { Text(LocalizedStringKey(row.kind)) }
                                else { Text(row.group).lineLimit(1) }
                                Text(row.created, style: .relative).lineLimit(1)
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 5)
                }
                if row.kind != "file" {
                    Button {
                        if let data = row.image {
                            guard let image = UIImage(data: data) else {
                                error = CocoaError(.fileReadCorruptFile).localizedDescription
                                return
                            }
                            UIPasteboard.general.image = image
                        } else {
                            UIPasteboard.general.string = row.text
                        }
                        attempt { row.lastUsed = Date(); try Library.save(context) }
                        copied = row.id
                    } label: {
                        Label("copy", systemImage: copied == row.id ? "checkmark" : "doc.on.doc")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.borderless)
                    .task(id: copied) {
                        guard copied == row.id else { return }
                        do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
                        if copied == row.id { copied = nil }
                    }
                }
            }
            .swipeActions(edge: .leading) {
                Button { changePin(row) } label: {
                    Label(LocalizedStringKey(row.pinned ? "unpin" : "pin"), systemImage: row.pinned ? "pin.slash" : "pin")
                }.tint(.accentColor)
            }
            .swipeActions {
                Button("delete", role: .destructive) {
                    attempt { try Library.change(row, in: context) { context.delete(row) } }
                }
            }
        }
    }

    private func changePin(_ row: Record) {
        attempt {
            try Library.change(row, in: context) {
                row.pinned.toggle()
                if !row.pinned && !row.phrase { row.onKeyboard = false }
            }
        }
    }

    private var filters: some View {
        Menu {
            Button("all", systemImage: "tray.full") { clearFilter(); today = false }
            Menu("types", systemImage: "square.grid.2x2") {
                ForEach(types, id: \.self) { kind in
                    let count = local.lazy.filter { $0.kind == kind }.count
                    if count > 0 {
                        Button { clearFilter(); filter = kind } label: {
                            Text(LocalizedStringKey(kind)) + Text(verbatim: "  \(count)")
                        }
                    }
                }
            }
            Menu("group", systemImage: "folder") {
                ForEach(groups, id: \.self) { name in
                    Button { clearFilter(); group = name } label: { Text(verbatim: "\(name)  \(local.filter { $0.group == name }.count)") }
                }
                Button("new.group", systemImage: "folder.badge.plus") { groupName = ""; creatingGroup = true }
            }
            Menu("apps", systemImage: "macbook") {
                ForEach(appNames, id: \.self) { name in
                    Button { clearFilter(); source = ":" + name } label: {
                        let count = local.filter { ($0.sourceApp ?? "") == name }.count
                        Text(verbatim: "\(name.isEmpty ? String(localized: "other") : name)  \(count)")
                    }
                }
            }
            Button("phrases", systemImage: "keyboard") { clearFilter(); phrases = true }
            Divider()
            Toggle("today", isOn: $today)
            Toggle("oldest", isOn: $oldest)
        } label: { Label("filter", systemImage: "line.3.horizontal.decrease") }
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
                    draft = Draft(record: row, text: row.text, group: row.group, phrase: row.phrase, pinned: row.pinned, localOnly: row.localOnly, showInKeyboard: row.onKeyboard)
                }
                if !row.phrase { Button("make.phrase") { draft = Draft(record: row, text: row.text, group: row.group, phrase: true, pinned: row.pinned, localOnly: row.localOnly, showInKeyboard: row.onKeyboard) } }
            }
            Button(LocalizedStringKey(row.pinned ? "unpin" : "pin")) { changePin(row) }
            if row.kind == "file" && row.bookmark == nil { Text("file.reselect") }
            if row.waitingToSend {
                Button("cancel.send") { attempt { row.waitingToSend = false; try Library.save(context) } }
            }
        }
    }

    private func accessBinding(_ read: @escaping (KeyboardAccess) -> Bool,
                               _ update: @escaping (inout KeyboardAccess, Bool) -> Void) -> Binding<Bool> {
        Binding(get: { read(keyboard) }, set: { value in
            var next = keyboard
            update(&next, value)
            do { try Library.setAccess(next, device: nil, context: context); keyboard = next; keyboardIssue = nil }
            catch { keyboardIssue = error.localizedDescription }
        })
    }

    private var keyboardSettings: some View {
        Form {
            Section {
                Text("keyboard.help")
                Toggle("keyboard.lastDay", isOn: accessBinding({ $0.recent }, { $0.recent = $1 }))
            } footer: { Text("keyboard.scope") }
            if !groups.isEmpty {
                Section("group") {
                    ForEach(groups, id: \.self) { name in
                        Toggle(name, isOn: accessBinding({ $0.groupNames.contains(name) }, { access, enabled in
                            if enabled { access.groupNames.insert(name) } else { access.groupNames.remove(name) }
                        }))
                    }
                }
            }
            if let keyboardIssue { Text(keyboardIssue) }
        }.navigationTitle("keyboard.settings").navigationBarTitleDisplayMode(.inline)
    }

    private var preferences: some View {
        NavigationStack {
            Form {
                Section("local") {
                    NavigationLink { MobileAppearance() } label: { Label("appearance", systemImage: "paintpalette") }
                    NavigationLink { keyboardSettings } label: { Label("keyboard.settings", systemImage: "keyboard") }
                    LabeledContent("history", value: String(local.count))
                    Text("local.privacy")
                }
                if let inboxIssue { Section("share") { Text(inboxIssue) } }
                if let keyboardIssue { Section("keyboard.settings") { Text(keyboardIssue) } }
                Button("retry") { reload() }
            }.navigationTitle("settings").navigationBarTitleDisplayMode(.inline).toolbar { Button("done") { settings = false } }
        }
    }
}

private struct RecordIcon: View {
    let row: Record

    private var style: (String, Color) {
        if row.phrase { return ("text.bubble", row.onKeyboard ? .accentColor : .secondary) }
        switch row.kind {
        case "file": return ("doc", .blue)
        case "link": return ("link", .green)
        case "image": return ("photo", .purple)
        default: return ("text.alignleft", .accentColor)
        }
    }

    var body: some View {
        Group {
            if let data = row.image, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: style.0)
                    .font(.title3)
                    .foregroundStyle(style.1)
                    .frame(width: 42, height: 42)
                    .background(style.1.opacity(0.12))
            }
        }
        .frame(width: 42, height: 42)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct Editor: View {
    @State var draft: Draft
    let groups: [String]
    let save: (Draft) -> Void
    @Environment(\.dismiss) private var dismiss
    private var commit: some View {
        Button("save", systemImage: "checkmark") { save(draft) }
            .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                TextEditor(text: $draft.text).frame(minHeight: 150)
                HStack {
                    TextField("group", text: $draft.group)
                    if !groups.isEmpty {
                        Menu("group", systemImage: "folder") {
                            ForEach(groups, id: \.self) { name in
                                Button(name) { draft.group = name }
                            }
                        }.labelStyle(.iconOnly)
                    }
                }
                PasteButton(payloadType: String.self) { if let text = $0.first { draft.text = text } }
                Toggle("pin", isOn: $draft.pinned)
                Toggle("phrase", isOn: $draft.phrase)
                Toggle("private.item", isOn: $draft.localOnly)
                if draft.phrase || draft.pinned {
                    if draft.localOnly || MobilePrivacy.excluded(draft.text) || MobilePrivacy.excluded(draft.group) {
                        Text("keyboard.blocked").foregroundStyle(.secondary)
                    } else {
                        Toggle("keyboard.show", isOn: $draft.showInKeyboard)
                    }
                }
            }
            .navigationTitle(LocalizedStringKey(draft.phrase ? "phrase" : "history"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if #available(iOS 26, *) {
                        commit.buttonStyle(.glass)
                    } else {
                        commit
                    }
                }
            }
        }
    }
}
