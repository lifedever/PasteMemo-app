import SwiftUI
import SwiftData
import UniformTypeIdentifiers

@main struct MobileApp: App {
    @AppStorage("appearanceMode") private var theme = MobileTheme.system
    var body: some Scene {
        WindowGroup {
            switch Library.container {
            case .success(let container): Home().modelContainer(container)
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
        case .history: "list.clipboard"
        case .pinned: "pin"
        case .search: "magnifyingglass"
        case .transfer: "arrow.right.arrow.left"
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
    @Environment(\.colorScheme) private var systemScheme
    @ScaledMetric(relativeTo: .title2) private var headingSize = 23.0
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
        .tint(accent.ink(systemScheme))
        .onChange(of: phase, initial: true) { _, current in
            if current == .active { reload() }
        }
        .onChange(of: tab) { _, _ in settings = false; selectedRow = nil; search = ""; clearFilter(); today = false }
        .sheet(item: $draft) { value in Editor(draft: value, groups: groups, save: save)
                .presentationDetents([.height(350), .large]).presentationDragIndicator(.visible) }
        .sheet(isPresented: $switching) { devicePicker }
        .sheet(isPresented: $pairing) { PairMac(link: devices) }
        .onChange(of: devices.selected) {
            selectedRow = nil; settings = false
            search = ""; clearFilter(); today = false; reload()
        }
        .alert("error", isPresented: Binding(get: { devices.issue != nil && !pairing }, set: { if !$0 { devices.issue = nil } })) {
            Button("ok") { devices.issue = nil }
        } message: { Text(devices.issue ?? "") }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
            attempt {
                for url in try result.get() {
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let bookmark = try url.bookmarkData(options: .minimalBookmark)
                    let record = Record(url.lastPathComponent, kind: "file")
                    record.deviceID = devices.selected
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
                    let item = MobileGroup(name, position: storedGroups.count)
                    item.deviceID = devices.selected
                    context.insert(item)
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

    @Namespace private var selectedTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewBuilder private var navigation: some View {
        if #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .phone {
            screen(tab).id(tab)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    let pending = local.filter(\.waitingToSend)
                    VStack(spacing: 8) {
                        if tab != .transfer && tab != .search && !pending.isEmpty {
                            Button { tab = .transfer } label: {
                                HStack {
                                    Image(systemName: "arrow.up.circle")
                                    Text("transfer.pending")
                                    Text(pending.count, format: .number).monospacedDigit()
                                    Spacer()
                                    Image(systemName: "chevron.forward")
                                }.padding(.horizontal).frame(minHeight: 44).contentShape(Capsule())
                            }.memoGlass()
                        }
                        if tab == .search { searchBar } else { dock }
                    }.padding(.horizontal, 18).padding(.bottom, tab == .search ? 9 : -6)
                }
        } else { tabs }
    }

    @available(iOS 26, *)
    private var dock: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 12) {
                HStack(spacing: 0) {
                    ForEach([SectionID.history, .pinned, .transfer], id: \.self) { page in
                        let chosen = tab == page
                        Button {
                            if chosen { settings = false }
                            else { tab = page }
                        } label: {
                            VStack(spacing: 3) {
                                Image(systemName: page.icon).font(.system(size: 22, weight: .medium))
                                Text(LocalizedStringKey(page.rawValue)).font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(chosen ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                            .frame(maxWidth: .infinity, minHeight: 54)
                            .background {
                                if chosen {
                                    Capsule().fill(accent.color.opacity(0.14))
                                        .matchedGeometryEffect(id: "tab", in: selectedTab)
                                }
                            }.contentShape(Capsule())
                        }.accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }.padding(5).memoGlass().animation(reduceMotion ? nil : .snappy, value: tab)
                Button { returnTab = tab; tab = .search } label: {
                    Image(systemName: "magnifyingglass").font(.system(size: 23, weight: .medium))
                        .frame(width: 64, height: 64).contentShape(Circle())
                        .foregroundStyle(tab == .search ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                }.accessibilityLabel(Text("search")).glassEffect(.regular.interactive(), in: Circle())
            }.buttonStyle(.plain)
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

    @StateObject private var devices = ComputerLink()
    @State private var switching = false
    @State private var pairing = false
    @State private var removing: PairedDevice?
    @AppStorage("settingsAccent") private var accent = MobileAccent.orange

    private var myDevice: String {
        UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "my.pad") : String(localized: "my.phone")
    }

    @FocusState private var searchFocus: Bool
    @State private var returnTab = SectionID.history

    private var searchBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                TextField("search", text: $search).focused($searchFocus)
                    .submitLabel(.search).autocorrectionDisabled()
            }.padding(.horizontal, 18).frame(minHeight: 54).memoGlass()
            Button { tab = returnTab } label: { action("cancel", "xmark").frame(width: 54, height: 54) }
                .buttonStyle(.plain).memoGlass()
        }
    }

    private func highlighted(_ text: String) -> Text {
        guard tab == .search, !search.isEmpty else { return Text(text) }
        var value = AttributedString(text)
        if let range = value.range(of: search, options: [.caseInsensitive, .diacriticInsensitive]) {
            value[range].backgroundColor = accent.color.opacity(0.18)
        }
        return Text(value)
    }

    private func screen(_ page: SectionID) -> some View {
        NavigationStack {
            Group {
                if page == .search {
                    if #available(iOS 26, *), UIDevice.current.userInterfaceIdiom == .phone {
                        list(page)
                            .onAppear { searchFocus = true }
                            .navigationTitle(devices.current?.name ?? myDevice)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button("back", systemImage: "chevron.backward") { tab = returnTab }
                                }
                                ToolbarItem(placement: .topBarTrailing) { filters }
                            }
                    } else {
                        list(page).searchable(text: $search, prompt: "search")
                            .navigationTitle("search").navigationBarTitleDisplayMode(.inline)
                            .toolbar { ToolbarItem(placement: .topBarTrailing) { filters } }
                    }
                } else {
                    VStack(spacing: 0) {
                        header(page)
                        list(page)
                    }
                    .toolbar(.hidden, for: .navigationBar)
                }
            }
            .navigationDestination(item: $selectedRow) { row in
                detail(row).toolbar(.visible, for: .navigationBar).navigationBarTitleDisplayMode(.inline)
            }
            .navigationDestination(isPresented: Binding(get: { settings && page == tab },
                                                        set: { if page == tab { settings = $0 } })) {
                preferences.toolbar(.visible, for: .navigationBar)
            }
        }
        .id(devices.selected)
    }

    private func header(_ page: SectionID) -> some View {
        HStack(spacing: 6) {
            if page == .transfer { Text("transfer").font(.title2.bold()) }
            else {
                Button { switching = true } label: {
                    HStack(spacing: 7) {
                        Text(devices.current?.name ?? myDevice).font(.system(size: headingSize, weight: .bold))
                            .lineLimit(1).minimumScaleFactor(0.72)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary).frame(width: 19, height: 19)
                            .background(Color(uiColor: .tertiarySystemFill), in: Circle())
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.accessibilityHint(Text("devices.switch"))
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                if page == .history { filters }
                if page != .transfer {
                    Button {
                        draft = Draft(group: group, phrase: phrases, pinned: page == .pinned)
                    } label: { action("add", "plus") }
                }
                Button { settings = true } label: { action("settings", "gearshape") }
            }.labelStyle(.iconOnly).padding(.horizontal, 4).memoGlass().fixedSize()
        }.buttonStyle(.plain).foregroundStyle(.primary)
            .padding(.leading, 23).padding(.trailing, 20).padding(.vertical, 6)
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).labelStyle(.iconOnly).font(.system(size: 21))
            .frame(width: 44, height: 44).contentShape(Rectangle())
    }

    private var devicePicker: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    deviceChoice(nil)
                    ForEach(devices.known) { device in
                        Divider()
                        deviceChoice(device)
                    }
                    Divider()
                    Button { switching = false; pairing = true } label: {
                        deviceAction("devices.new", "plus")
                    }
                    Divider().padding(.leading, 72)
                    Button { switching = false; settings = true } label: {
                        deviceAction("devices.manage", "gearshape")
                    }.foregroundStyle(.primary)
                }.padding(.horizontal, 22)
            }.scrollBounceBehavior(.basedOnSize)
                .navigationTitle("devices.switch").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("cancel", systemImage: "xmark") { switching = false } }
        }.presentationDetents([.height(320 + 76 * CGFloat(min(devices.known.count, 3))), .large])
            .presentationDragIndicator(.visible)
    }

    private func deviceAction(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).frame(width: 60)
            Text(title).font(.headline)
            Spacer()
            Image(systemName: "chevron.forward").foregroundStyle(.secondary).font(.footnote)
        }.frame(minHeight: 62).contentShape(Rectangle())
    }

    private func deviceChoice(_ peer: PairedDevice?) -> some View {
        Button {
            devices.selected = peer?.id
            switching = false
        } label: {
            HStack(spacing: 12) {
                DeviceArt(phone: peer == nil)
                VStack(alignment: .leading, spacing: 5) {
                    Text(peer?.name ?? myDevice).font(.headline)
                    Text(peer?.shortID ?? String(localized: "private.item")).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if devices.selected == peer?.id { Image(systemName: "checkmark").bold().foregroundStyle(.tint) }
                else { Image(systemName: "chevron.forward").foregroundStyle(.secondary) }
            }.frame(minHeight: 76).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func pasteFirst() {
        let board = UIPasteboard.general
        if let text = board.string, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            save(Draft(text: text))
        } else if let data = board.image?.pngData() {
            let row = Record(String(localized: "image"), kind: "image")
            row.deviceID = devices.selected
            row.image = data
            attempt { context.insert(row); try Library.save(context) }
        } else { error = String(localized: "paste.empty") }
    }

    private func clearFilter() {
        group = ""; source = ""; filter = ""; phrases = false
    }

    private var local: [Record] { records.filter { $0.deviceID == devices.selected } }
    private var groups: [String] {
        let stored = storedGroups.filter { $0.deviceID == devices.selected }.map(\.name)
        return stored + Set(local.map(\.group)).subtracting(stored + [""]).sorted()
    }
    private var appNames: [String] { Set(local.map { $0.sourceApp ?? "" }).sorted() }
    private let types = ["text","image","link","color","code","file","document","video","audio","archive","application"]

    private func reload() {
        do { try Library.importShares(context); inboxIssue = nil }
        catch { inboxIssue = error.localizedDescription }
        do { keyboard = try Library.options(for: devices.selected); try Library.refreshKeyboard(context); keyboardIssue = nil }
        catch { keyboardIssue = error.localizedDescription }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { self.error = error.localizedDescription }
    }

    private func change(_ apply: () -> Void) throws {
        try Library.invalidateKeyboard()
        apply()
        try Library.save(context)
        do { try Library.refreshKeyboard(context); keyboardIssue = nil }
        catch { keyboardIssue = error.localizedDescription }
    }

    private func save(_ value: Draft) {
        let row = value.record ?? Record(value.text)
        attempt {
            try change {
                if value.record == nil { row.deviceID = devices.selected; context.insert(row) }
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
                VStack(spacing: 18) {
                    Button { if devices.known.isEmpty { pairing = true } else { switching = true } } label: {
                        HStack(spacing: 14) {
                            DeviceArt(phone: false)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(devices.current?.name ?? String(localized: "pair")).font(.title3.bold())
                                Text(devices.current?.shortID ?? String(localized: "transfer.network"))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.forward").foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    HStack(spacing: 10) {
                        Button { picking = true } label: { transferAction("send.files", "square.and.arrow.up") }
                        Button { pairing = true } label: { transferAction("receive.files", "square.and.arrow.down") }
                            .disabled(devices.current != nil)
                    }.buttonStyle(.plain)
                }.padding(.bottom, 16).listRowSeparator(.hidden)
                if !rows.isEmpty { Section("transfer.pending") { entries(rows) } }
                else { Text("transfer.empty").foregroundStyle(.secondary).listRowSeparator(.hidden) }
            }.listStyle(.plain)
        } else if local.isEmpty && page == .history && selection == nil && !today {
            FirstRecord(paste: pasteFirst) { pairing = true }
        } else {
            List {
                if page == .search {
                    LabeledContent("history", value: String(rows.count))
                        .font(.subheadline).foregroundStyle(.secondary).listRowSeparator(.hidden)
                }
                if let selection, page != .pinned {
                    Button { clearFilter() } label: {
                        Label(selection, systemImage: "xmark.circle.fill").font(.subheadline)
                    }
                }
                if rows.isEmpty {
                    ContentUnavailableView(LocalizedStringKey(page.rawValue + ".empty"), systemImage: page.icon)
                        .listRowSeparator(.hidden)
                } else if phrases && page == .history {
                    let shared = rows.filter(\.onKeyboard)
                    let others = rows.filter { !$0.onKeyboard }
                    if !shared.isEmpty { Section("keyboard.visible") { entries(shared) } }
                    if !others.isEmpty { Section("keyboard.other") { entries(others) } }
                } else { entries(rows) }
            }.listStyle(.plain)
        }
    }

    private func transferAction(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        HStack {
            Image(systemName: symbol).foregroundStyle(.tint)
            Text(title).font(.callout.weight(.semibold))
        }.frame(maxWidth: .infinity, minHeight: 46)
            .background(Color(uiColor: .secondarySystemBackground), in: Capsule())
    }

    @State private var copied: UUID?
    @State private var selectedRow: Record?

    private func entries(_ rows: [Record]) -> some View {
        ForEach(rows) { row in
            HStack(spacing: 12) {
                Button { selectedRow = row } label: {
                    HStack(spacing: 13) {
                        if row.image != nil || row.kind == "file" { RecordIcon(row: row).accessibilityHidden(true) }
                        VStack(alignment: .leading, spacing: 7) {
                            highlighted(row.text).font(.body).fontWeight(row.kind == "text" ? .regular : .semibold)
                                .lineSpacing(3).lineLimit(2)
                            HStack(spacing: 6) {
                                if row.pinned { Image(systemName: "pin.fill").rotationEffect(.degrees(30)).foregroundStyle(.tint).accessibilityLabel(Text("pin")) }
                                else { Image(systemName: metaSymbol(row)) }
                                Text(row.sourceApp ?? (row.group.isEmpty ? NSLocalizedString(row.kind, comment: "") : row.group))
                                Text(verbatim: "·")
                                Text(row.lastUsed ?? row.created, format: .relative(presentation: .named))
                            }.font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: row.image != nil || row.kind == "file" ? 58 : 44, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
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
                    .font(.system(size: 20)).tint(copied == row.id ? accent.color : .secondary)
                    .task(id: copied) {
                        guard copied == row.id else { return }
                        do { try await Task.sleep(for: .seconds(1.4)) } catch { return }
                        if copied == row.id { copied = nil }
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 15, leading: 22, bottom: 15, trailing: 13))
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .swipeActions(edge: .leading) {
                Button { changePin(row) } label: {
                    Label(LocalizedStringKey(row.pinned ? "unpin" : "pin"), systemImage: row.pinned ? "pin.slash" : "pin")
                }.tint(.accentColor)
            }
            .swipeActions {
                Button("delete", role: .destructive) {
                    attempt { try change { context.delete(row) } }
                }
            }
        }
    }

    private func changePin(_ row: Record) {
        attempt {
            try change {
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
        } label: { action("filter", "line.3.horizontal.decrease") }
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
                if !row.localOnly && !MobilePrivacy.excluded(row.text) {
                    ForEach(devices.known.filter { row.deviceID == nil || row.deviceID == $0.id }) { peer in
                        Button {
                            Task { await devices.copy(row, to: peer) }
                        } label: {
                            HStack {
                                Label(LocalizedStringKey(devices.sent == row.id && devices.destination == peer.id ? "pair.sent" : "pair.send"),
                                      systemImage: "laptopcomputer")
                                Spacer()
                                Text(peer.name + " · " + peer.shortID).foregroundStyle(.secondary)
                            }
                        }.disabled(devices.sending)
                    }
                }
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
            do { try Library.setAccess(next, device: devices.selected, context: context); keyboard = next; keyboardIssue = nil }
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

    private func metaSymbol(_ row: Record) -> String {
        switch row.kind {
        case "link": "link"
        case "image": "photo"
        case "file": "doc"
        default: "text.alignleft"
        }
    }

    private var preferences: some View {
        List {
            Section {
                ForEach(devices.known) { peer in
                    NavigationLink {
                        Form {
                            LabeledContent("devices.id", value: peer.shortID)
                            Button("devices.remove", role: .destructive) { removing = peer }
                                .confirmationDialog("devices.remove", isPresented: Binding(get: { removing != nil },
                                    set: { if !$0 { removing = nil } }), presenting: removing) { target in
                                    Button("devices.remove", role: .destructive) {
                                        attempt {
                                            try Library.invalidateKeyboard()
                                            try devices.remove(target)
                                            settings = false
                                            reload()
                                        }
                                    }
                                } message: { _ in Text("devices.remove.note") }
                        }.navigationTitle(peer.name).navigationBarTitleDisplayMode(.inline)
                    } label: { Label(peer.name + " · " + peer.shortID, systemImage: "laptopcomputer") }
                }
                Button { pairing = true } label: { Label("devices.new", systemImage: "plus") }
            } header: { sectionHeading("devices.paired") }
                .listRowBackground(Color(uiColor: .secondarySystemBackground))
            Section {
                NavigationLink {
                    MobileAppearance().tint(accent.color)
                } label: {
                    HStack {
                        Label("appearance", systemImage: "drop")
                        Spacer()
                        Circle().fill(accent.color).frame(width: 15, height: 15)
                        Text(LocalizedStringKey("accent." + accent.rawValue)).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                NavigationLink {
                    Form { Text("local.privacy") }.navigationTitle("privacy").navigationBarTitleDisplayMode(.inline)
                } label: { Label("privacy", systemImage: "lock") }
                NavigationLink {
                    Form {
                        LabeledContent("history", value: String(local.count))
                        LabeledContent("pinned", value: String(local.filter(\.pinned).count))
                        LabeledContent("group", value: String(groups.count))
                    }.navigationTitle("storage").navigationBarTitleDisplayMode(.inline)
                } label: { Label("storage", systemImage: "folder") }
                NavigationLink { keyboardSettings } label: { Label("keyboard.settings", systemImage: "keyboard") }
            } header: { sectionHeading("local") }
                .listRowBackground(Color(uiColor: .secondarySystemBackground))
            Section {
                NavigationLink {
                    Form { Text("shortcut.hint") }.navigationTitle("shortcut").navigationBarTitleDisplayMode(.inline)
                } label: { Label("shortcut", systemImage: "arrow.right.arrow.left") }
                NavigationLink {
                    Form {
                        LabeledContent("version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                        LabeledContent("build", value: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "")
                    }.navigationTitle("about").navigationBarTitleDisplayMode(.inline)
                } label: { Label("about", systemImage: "list.clipboard") }
            } header: { sectionHeading("more") }
                .listRowBackground(Color(uiColor: .secondarySystemBackground))
            if let inboxIssue { Section("share") { Text(inboxIssue) } }
            if let keyboardIssue { Section("keyboard.settings") { Text(keyboardIssue) } }
            if inboxIssue != nil || keyboardIssue != nil { Button("retry") { reload() } }
        }.listStyle(.insetGrouped)
            .environment(\.defaultMinListRowHeight, 54)
            .listSectionSpacing(18)
            .tint(Color.primary)
            .scrollContentBackground(.hidden)
            .background(Color(uiColor: .systemBackground))
            .navigationTitle("settings").navigationBarTitleDisplayMode(.inline)
    }

    private func sectionHeading(_ key: LocalizedStringKey) -> some View {
        Text(key).textCase(nil).font(.headline).foregroundStyle(.primary).padding(.leading, -17)
    }
}

private struct RecordIcon: View {
    let row: Record

    private var style: (String, Color) {
        if row.phrase { return ("text.bubble", row.onKeyboard ? .accentColor : .secondary) }
        switch row.kind {
        case "file": return (row.text.hasSuffix(".pdf") ? "doc.richtext.fill" : "doc.fill", row.text.hasSuffix(".pdf") ? .red : .blue)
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
                    .font(.system(size: 42))
                    .foregroundStyle(style.1.gradient)
                    .frame(width: 66, height: 58)
            }
        }
        .frame(width: 66, height: 58)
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
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    TextEditor(text: $draft.text).frame(minHeight: 92)
                        .scrollContentBackground(.hidden)
                        .background(alignment: .topLeading) {
                            if draft.text.isEmpty {
                                Text("new.placeholder").foregroundStyle(.secondary).padding(.top, 8).padding(.leading, 5)
                            }
                        }
                    Button {
                        if let value = UIPasteboard.general.string { draft.text = value }
                    } label: {
                        Label("paste", systemImage: "list.clipboard").font(.subheadline.bold())
                            .padding(.horizontal, 16).frame(minHeight: 44)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }.buttonStyle(.plain)
                    Divider()
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        TextField("group", text: $draft.group)
                        if !groups.isEmpty {
                            Menu("group", systemImage: "chevron.down") {
                                ForEach(groups, id: \.self) { name in
                                    Button(name) { draft.group = name }
                                }
                            }.labelStyle(.iconOnly)
                        }
                    }.frame(minHeight: 44)
                    DisclosureGroup("options") {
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
                }.padding(.horizontal, 22).padding(.top, 10)
            }
            .navigationTitle(LocalizedStringKey(draft.phrase ? "phrase" : draft.record == nil ? "new.record" : "edit"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("cancel", systemImage: "xmark") { dismiss() } }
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
