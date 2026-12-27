import SwiftUI
import WebKit

@MainActor
final class WebPreviewPool {
    // 每个窗口只在首次预览网页时创建一个浏览器。放大层借用同一页，
    // 不发起第二次请求，也不会搬走另一个窗口里的 WKWebView。
    private static let sessions = NSMapTable<NSWindow, WebPreviewPool>.weakToStrongObjects()

    static func session(for window: NSWindow) -> WebPreviewPool {
        if let pool = sessions.object(forKey: window) { return pool }
        let pool = WebPreviewPool()
        sessions.setObject(pool, forKey: window)
        return pool
    }

    private let webView: WKWebView
    private let coordinator = Coordinator()
    private weak var inline: WebPreviewContainerView?
    private weak var enlarged: WebPreviewContainerView?
    private var active: WebPreviewContainerView? { enlarged ?? inline }
    private var ready = false

    private init() {
        let config = WKWebViewConfiguration()
        config.mediaTypesRequiringUserActionForPlayback = .all
        let prefs = WKWebpagePreferences()
        // The per-navigation `decidePolicyFor:preferences:` callback overrides
        // this on every load by reading the current `previewExecutesJavaScript`
        // setting, so toggling the user preference takes effect immediately
        // without rebuilding the shared web view.
        prefs.allowsContentJavaScript = true
        config.defaultWebpagePreferences = prefs

        let viewportScript = WKUserScript(
            source: """
            var meta = document.querySelector('meta[name="viewport"]');
            if (!meta) {
                meta = document.createElement('meta');
                meta.name = 'viewport';
                document.head.appendChild(meta);
            }
            meta.content = 'width=device-width, initial-scale=1.0, shrink-to-fit=yes';
            """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        let muteScript = WKUserScript(
            source: """
            document.querySelectorAll('video, audio').forEach(function(el) {
                el.pause();
                el.muted = true;
                el.autoplay = false;
                el.removeAttribute('autoplay');
            });
            var obs = new MutationObserver(function() {
                document.querySelectorAll('video, audio').forEach(function(el) {
                    el.pause();
                    el.muted = true;
                    el.autoplay = false;
                    el.removeAttribute('autoplay');
                });
            });
            obs.observe(document.body || document.documentElement, { childList: true, subtree: true });
            """,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(viewportScript)
        config.userContentController.addUserScript(muteScript)

        webView = WKWebView(frame: .zero, configuration: config)
        // Anti-bot guards on sites like baidu.com serve a blank body to the
        // default WKWebView UA (it contains AppleWebKit without Version/…,
        // matching no real Safari release). Pretend to be a stock macOS
        // Safari so we receive the real page markup.
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
        webView.allowsMagnification = true
        webView.allowsBackForwardNavigationGestures = false
        webView.setValue(false, forKey: "drawsBackground")
        webView.navigationDelegate = coordinator
        coordinator.pool = self
    }

    func attach(to container: WebPreviewContainerView) {
        if container.isZoom { enlarged = container } else { inline = container }
        displayCurrentPage()
    }

    func detach(from container: WebPreviewContainerView) {
        if inline === container { inline = nil }
        if enlarged === container { enlarged = nil }
        displayCurrentPage()
    }

    func displayCurrentPage() {
        guard let container = active else {
            webView.stopLoading()
            webView.removeFromSuperview()
            coordinator.loadedURL = nil
            ready = false
            return
        }
        let moved = webView.superview !== container
        if moved {
            webView.removeFromSuperview()
            webView.frame = container.bounds
            webView.autoresizingMask = [.width, .height]
            container.addSubview(webView)
        }
        if UserDefaults.standard.bool(forKey: "offlineModeEnabled") {
            webView.stopLoading()
            coordinator.loadedURL = nil
            notifyReady(false)
            return
        }
        if coordinator.loadedURL == container.url {
            if moved { notifyReady(ready) }
            return
        }
        webView.stopLoading()
        coordinator.loadedURL = container.url
        notifyReady(false)
        webView.load(URLRequest(url: container.url, timeoutInterval: 15))
    }

    private func notifyReady(_ ready: Bool) {
        self.ready = ready
        // attach/update 在 SwiftUI 布局期间调用。只向当前还在显示的接收方交付。
        DispatchQueue.main.async { [weak self, weak container = active] in
            guard let self, let container, self.active === container, self.ready == ready else { return }
            container.onReadyStateChange?(ready)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loadedURL: URL?
        weak var pool: WebPreviewPool?

        // Reject responses that would trigger silent full-file downloads when a
        // user merely browses clipboard history — copying a dmg/zip/PDF direct
        // link must never balloon into actually transferring the file. See
        // issue #46. Caps deliberately leave headroom for fat marketing pages
        // and reasonable image previews while still capping the worst case.
        static let htmlResponseCap: Int64 = 5_000_000
        static let imageResponseCap: Int64 = 10_000_000

        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            // Each navigation honours the current user setting; defaults to ON
            // to preserve preview fidelity for legacy users.
            let allowJS = (UserDefaults.standard.object(forKey: "previewExecutesJavaScript") as? Bool) ?? true
            preferences.allowsContentJavaScript = allowJS

            if action.navigationType == .linkActivated {
                if let url = action.request.url {
                    NSWorkspace.shared.open(url)
                }
                decisionHandler(.cancel, preferences)
            } else {
                decisionHandler(.allow, preferences)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
        ) {
            let mimeType = (navigationResponse.response.mimeType ?? "").lowercased()
            let isHTML = mimeType.contains("html") || mimeType.contains("xml")
            let isImage = mimeType.hasPrefix("image/")

            guard isHTML || isImage else {
                // Anything else (application/pdf, octet-stream, video, audio,
                // …) would have WebKit start downloading the body. Refuse so
                // the static fallback card stays visible.
                decisionHandler(.cancel)
                return
            }

            let expected = navigationResponse.response.expectedContentLength
            let cap = isImage ? Coordinator.imageResponseCap : Coordinator.htmlResponseCap
            if expected > 0 && expected > cap {
                decisionHandler(.cancel)
                return
            }

            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            // Ready stays false; caller keeps the static fallback visible.
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            // Ready stays false; caller keeps the static fallback visible.
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            // Do not flip the ready state on commit — some sites (e.g.
            // baidu.com) commit a navigation but then render blank or stall,
            // leaving the viewer staring at an empty webview. Wait for
            // didFinish which only fires after the document is fully loaded.
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            pool?.notifyReady(true)
        }
    }
}

final class WebPreviewContainerView: NSView {
    var url: URL
    let isZoom: Bool
    var onReadyStateChange: ((Bool) -> Void)?
    private(set) weak var pool: WebPreviewPool?

    init(url: URL, isZoom: Bool, onReadyStateChange: ((Bool) -> Void)?) {
        self.url = url
        self.isZoom = isZoom
        self.onReadyStateChange = onReadyStateChange
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let next = window.map { WebPreviewPool.session(for: $0) }
        guard pool !== next else { return }
        disconnect()
        pool = next
        next?.attach(to: self)
    }

    func disconnect() {
        pool?.detach(from: self)
        pool = nil
    }
}

struct WebPreviewView: NSViewRepresentable {
    let url: URL
    var isZoom = false
    var onReadyStateChange: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> WebPreviewContainerView {
        WebPreviewContainerView(url: url, isZoom: isZoom, onReadyStateChange: onReadyStateChange)
    }

    func updateNSView(_ view: WebPreviewContainerView, context: Context) {
        view.onReadyStateChange = onReadyStateChange
        if view.url != url {
            view.url = url
            view.pool?.displayCurrentPage()
        }
    }

    static func dismantleNSView(_ view: WebPreviewContainerView, coordinator: ()) {
        view.disconnect()
    }
}
