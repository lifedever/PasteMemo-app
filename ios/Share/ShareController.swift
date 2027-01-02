import ImageIO
import UIKit
import UniformTypeIdentifiers

final class ShareController: UIViewController {
    private let message = UILabel()
    private var task: Task<Void, Never>?
    private let save = UIButton(type: .system)
    private let send = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        view.tintColor = ExtensionPalette.inbox.tint
        let cancel = UIButton(type: .system)
        for (button, title) in [(save,"share.save"),(send,"share.send"),(cancel,"cancel")] {
            var style = button == save ? UIButton.Configuration.tinted() : .gray()
            style.cornerStyle = .capsule
            style.baseForegroundColor = button == save ? view.tintColor : .label
            style.title = NSLocalizedString(title, comment: "")
            button.configuration = style
            button.titleLabel?.font = .preferredFont(forTextStyle: .headline)
            button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        }
        save.addAction(UIAction { [weak self] _ in self?.accept(send: false) }, for: .touchUpInside)
        send.addAction(UIAction { [weak self] _ in self?.accept(send: true) }, for: .touchUpInside)
        cancel.addAction(UIAction { [weak self] _ in
            self?.task?.cancel()
            self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }, for: .touchUpInside)
        message.numberOfLines = 0
        message.textAlignment = .center
        message.text = NSLocalizedString("share.hint", comment: "")
        let stack = UIStackView(arrangedSubviews: [message,save,send,cancel])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor)
        ])
    }

    private func accept(send pending: Bool) {
        guard task == nil, let inputs = extensionContext?.inputItems as? [NSExtensionItem] else { return }
        save.isEnabled = false
        send.isEnabled = false
        task = Task {
            do {
                var items: [IncomingBatch.Item] = []
                for provider in inputs.flatMap({ $0.attachments ?? [] }) {
                    try Task.checkCancellation()
                    items.append(try await load(provider))
                }
                try Task.checkCancellation()
                guard !items.isEmpty else { throw CocoaError(.fileReadUnknown) }
                try IncomingBatch(version: 1, items: items, send: pending, created: Date()).enqueue()
                extensionContext?.completeRequest(returningItems: nil)
            } catch {
                if Task.isCancelled { return }
                message.text = error.localizedDescription
                task = nil
                save.isEnabled = true
                send.isEnabled = true
            }
        }
    }

    private func load(_ provider: NSItemProvider) async throws -> IncomingBatch.Item {
        typealias Item = IncomingBatch.Item
        func has(_ type: UTType) -> Bool { provider.hasItemConformingToTypeIdentifier(type.identifier) }
        if has(.fileURL) || has(.folder) {
            // A host's temporary URL is not a persistent grant. Keep only the selection hint.
            return Item(id: UUID(), kind: .file, value: provider.suggestedName ?? NSLocalizedString("file", comment: ""))
        }
        if has(.url) {
            let value = try await provider.loadItem(forTypeIdentifier: UTType.url.identifier)
            guard let url = value as? URL else { throw CocoaError(.fileReadCorruptFile) }
            return Item(id: UUID(), kind: url.isFileURL ? .file : .link, value: url.isFileURL ? url.lastPathComponent : url.absoluteString)
        }
        if has(.plainText) {
            let value = try await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier)
            guard let text = value as? String else { throw CocoaError(.fileReadCorruptFile) }
            return Item(id: UUID(), kind: .text, value: text)
        }
        if has(.image) {
            // The provider owns this URL only during the completion handler.
            let thumb: Data = try await withCheckedThrowingContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                    if let error { continuation.resume(throwing: error); return }
                    let options: [CFString: Any] = [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceCreateThumbnailWithTransform: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1024
                    ]
                    guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                          let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                          let data = UIImage(cgImage: preview).pngData() else {
                        continuation.resume(throwing: CocoaError(.fileReadCorruptFile))
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
            return Item(id: UUID(), kind: .image, value: provider.suggestedName ?? NSLocalizedString("image", comment: ""), data: thumb)
        }
        return Item(id: UUID(), kind: .file, value: provider.suggestedName ?? NSLocalizedString("file", comment: ""))
    }
}
