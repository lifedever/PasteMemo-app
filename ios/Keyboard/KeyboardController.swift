import UIKit

final class KeyboardController: UIInputViewController, UITableViewDataSource, UITableViewDelegate {
    private let table = UITableView()
    private var entries: [PhraseSnapshot.Entry] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        let globe = UIButton(type: .system)
        globe.setImage(UIImage(systemName: "globe"), for: .normal)
        globe.accessibilityLabel = NSLocalizedString("keyboard.next", comment: "")
        globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        table.dataSource = self
        table.delegate = self
        let stack = UIStackView(arrangedSubviews: [table, globe])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            globe.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refresh()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        entries.removeAll()
        table.reloadData()
    }

    private func refresh() {
        let label = UILabel()
        label.textAlignment = .center
        label.numberOfLines = 0
        do {
            entries = try PhraseSnapshot.read()
            label.text = NSLocalizedString("keyboard.empty", comment: "")
        } catch {
            entries = []
            label.text = NSLocalizedString("keyboard.unavailable", comment: "")
        }
        table.backgroundView = entries.isEmpty ? label : nil
        table.reloadData()
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "phrase") ?? UITableViewCell(style: .default, reuseIdentifier: "phrase")
        var content = cell.defaultContentConfiguration()
        content.text = entries[indexPath.row].text
        cell.contentConfiguration = content
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let selected = entries[indexPath.row]
        refresh()
        guard entries.contains(where: { $0.id == selected.id && $0.text == selected.text }) else { return }
        textDocumentProxy.insertText(selected.text)
    }
}
