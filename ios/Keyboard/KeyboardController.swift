import UIKit

final class KeyboardController: UIInputViewController, UITableViewDataSource, UITableViewDelegate {
    private let table = UITableView()
    private let chooser = UIButton(type: .system)
    private let search = UIButton(type: .system)
    private let keys = UIStackView()
    private var entries: [PhraseSnapshot.Entry] = []
    private var selectedSection = "all"
    private var selectedGroup: String?
    private var device: UUID?
    private var query = ""
    private var timer: Timer?

    private func title(_ key: String) -> String { NSLocalizedString("keyboard." + key, comment: "") }

    override func viewDidLoad() {
        super.viewDidLoad()
        let globe = UIButton(type: .system)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.accessibilityLabel = title("next")
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        table.dataSource = self
        table.delegate = self
        table.backgroundColor = .clear
        table.keyboardDismissMode = .none
        chooser.showsMenuAsPrimaryAction = true
        search.setImage(UIImage(systemName: "magnifyingglass"), for: .normal)
        search.accessibilityLabel = title("search")
        search.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            keys.isHidden.toggle()
            query = ""
            refresh()
        }, for: .touchUpInside)
        let toolbar = UIStackView(arrangedSubviews: [globe, chooser, UIView(), search])
        toolbar.spacing = 8
        for button in [globe, search] { button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true }
        keys.axis = .vertical
        keys.distribution = .fillEqually
        keys.isHidden = true
        for letters in ["ABCDEFGHI", "JKLMNOPQR", "STUVWXYZ⌫"] {
            let row = UIStackView()
            row.distribution = .fillEqually
            for letter in letters {
                let key = UIButton(type: .system)
                key.setTitle(String(letter), for: .normal)
                key.tintColor = .label
                key.addAction(UIAction { [weak self] _ in
                    guard let self else { return }
                    if letter == "⌫" { if !query.isEmpty { query.removeLast() } }
                    else { query.append(letter) }
                    refresh()
                }, for: .touchUpInside)
                row.addArrangedSubview(key)
            }
            keys.addArrangedSubview(row)
        }
        let stack = UIStackView(arrangedSubviews: [toolbar, table, keys])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let height = keys.heightAnchor.constraint(equalToConstant: 96)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 44), height
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        view.tintColor = ExtensionPalette.phrases.tint
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        timer?.invalidate()
        timer = nil
        entries.removeAll()
        query = ""
        keys.isHidden = true
        chooser.menu = nil
        chooser.setTitle(nil, for: .normal)
        table.reloadData()
    }

    private func matches(_ text: String) -> Bool {
        if query.isEmpty || text.localizedCaseInsensitiveContains(query) { return true }
        let latin = text.applyingTransform(.toLatin, reverse: false)?
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) ?? ""
        let words = latin.split(whereSeparator: \.isWhitespace)
        return words.joined().localizedCaseInsensitiveContains(query)
            || String(words.compactMap(\.first)).localizedCaseInsensitiveContains(query)
    }

    private func refresh() {
        let label = UILabel()
        label.textAlignment = .center
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .footnote)
        var next = [PhraseSnapshot.Entry]()
        do {
            let now = Date()
            let live = try PhraseSnapshot.read().filter {
                $0.sections != ["recent"] || ($0.recentUntil ?? .distantPast) > now
            }
            var macs: [UUID: String] = [:]
            for row in live {
                if let id = row.device, let name = row.deviceName { macs[id] = name }
            }
            if let device, macs[device] == nil {
                self.device = nil
                selectedSection = "all"
                selectedGroup = nil
                query = ""
            }
            let items = live.filter { $0.device == device }
            let groups = Set(items.compactMap(\.group)).sorted()
            if let selectedGroup, !groups.contains(selectedGroup) { self.selectedGroup = nil; selectedSection = "all" }
            func action(_ section: String, group: String? = nil) -> UIAction {
                UIAction(title: group ?? title(section), state: selectedSection == section && selectedGroup == group ? .on : .off) { [weak self] _ in
                    self?.selectedSection = section
                    self?.selectedGroup = group
                    self?.refresh()
                }
            }
            let choices = ["all","phrases","pinned","recent"].map { action($0) }
            var menu: [UIMenuElement] = choices + groups.map { action("groups", group: $0) }
            if !macs.isEmpty {
                func choose(_ id: UUID?, _ name: String) -> UIAction {
                    UIAction(title: name, state: device == id ? .on : .off) { [weak self] _ in
                        self?.device = id
                        self?.selectedGroup = nil
                        self?.selectedSection = "all"
                        self?.query = ""
                        self?.refresh()
                    }
                }
                let options = [choose(nil, title("local"))] + macs.sorted { $0.value < $1.value }.map { choose($0.key, $0.value) }
                menu.insert(UIMenu(title: title("devices"), children: options), at: 0)
            }
            chooser.menu = UIMenu(children: menu)
            let prefix = device.flatMap { macs[$0] }.map { $0 + " · " } ?? ""
            chooser.setTitle(prefix + (selectedGroup ?? title(selectedSection)) + " ﹀", for: .normal)
            next = items.filter {
                (selectedSection == "all" || $0.sections.contains(selectedSection))
                && (selectedSection != "recent" || ($0.recentUntil ?? .distantPast) > now)
                && (selectedGroup == nil || $0.group == selectedGroup)
                && matches($0.text)
            }
            label.text = items.isEmpty ? title("empty") : title("none")
        } catch {
            chooser.menu = nil
            chooser.setTitle(title("all"), for: .normal)
            label.text = title("unavailable")
        }
        search.setTitle(keys.isHidden ? nil : (query.isEmpty ? title("search") : query), for: .normal)
        table.backgroundView = next.isEmpty ? label : nil
        if entries != next { entries = next; table.reloadData() }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "phrase") ?? UITableViewCell(style: .default, reuseIdentifier: "phrase")
        var content = cell.defaultContentConfiguration()
        content.text = entries[indexPath.row].text
        content.textProperties.numberOfLines = 2
        cell.contentConfiguration = content
        cell.backgroundColor = .clear
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard entries.indices.contains(indexPath.row) else { return }
        let selected = entries[indexPath.row]
        refresh()
        guard entries.contains(selected) else { return }
        textDocumentProxy.insertText(selected.text)
        tableView.deselectRow(at: indexPath, animated: true)
    }
}
