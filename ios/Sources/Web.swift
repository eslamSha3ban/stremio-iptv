import SwiftUI
import WebKit

struct Video: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let resume: Int
    let live: Bool
}

private let origin = "http://127.0.0.1:7099"

/// Starts the built-in server, hosts the web UI and passes messages both ways.
@MainActor
final class Bridge: NSObject, ObservableObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    @Published var video: Video?
    let webView: WKWebView
    private var loadTries = 0

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "madar")
        // A button back to the IPTV login page, shown on the app's main screen only.
        let button = """
        (() => {
          if (!location.pathname.startsWith('/app/')) return;
          const b = document.createElement('button');
          b.textContent = 'IPTV';
          b.style.cssText = 'position:fixed;z-index:9999;left:12px;bottom:calc(env(safe-area-inset-bottom) + 84px);padding:9px 14px;border:0;border-radius:22px;background:#7b5bf5;color:#fff;font-weight:700;opacity:.92';
          b.onclick = () => { location.href = '/'; };
          const show = () => { b.style.display = /^#?\\/?$|^#\\/(\\?.*)?$/.test(location.hash) ? '' : 'none'; };
          addEventListener('hashchange', show); show();
          document.body.appendChild(b);
        })();
        """
        let back = """
        (() => {
          if (location.pathname !== '/') return;
          const a = document.createElement('a');
          a.href = '/app/'; a.textContent = 'افتح التطبيق ←';
          a.style.cssText = 'display:block;margin:16px;padding:14px;border-radius:12px;background:#7b5bf5;color:#fff;text-align:center;font-weight:700;text-decoration:none';
          document.body.prepend(a);
          if (!document.querySelector('meta[name=viewport]')) {
            const m = document.createElement('meta'); m.name = 'viewport'; m.content = 'width=device-width,initial-scale=1';
            document.head.appendChild(m);
          }
        })();
        """
        for source in [button, back] {
            webView.configuration.userContentController.addUserScript(
                WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        }
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .never

        let token = UUID().uuidString
        let home = strdup(NSHomeDirectory()), key = strdup(token)
        MadarStart(home, key)
        free(home); free(key)

        let cookie = HTTPCookie(properties: [
            .domain: "127.0.0.1", .path: "/", .name: "madar", .value: token,
        ])!
        webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie) { [weak self] in
            self?.load()
        }
    }

    private func load() {
        webView.load(URLRequest(url: URL(string: origin + "/app/")!))
    }

    // The server needs a moment to start listening.
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard loadTries < 40 else { return }
        loadTries += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.load() }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { load() }

    // Links to other sites open in Safari.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url { UIApplication.shared.open(url) }
        return nil
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.securityOrigin.host == "127.0.0.1",
              let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "play":
            guard let text = body["url"] as? String, let url = URL(string: text) else { return }
            video = Video(url: url, title: body["title"] as? String ?? "",
                          resume: (body["resume"] as? NSNumber)?.intValue ?? 0,
                          live: body["live"] as? Bool ?? false)
        case "stop":
            video = nil
        default:
            break
        }
    }

    /// Sends a player event to the web UI.
    func send(_ event: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: event),
              let json = String(data: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.madarPlayer && window.madarPlayer(\(json))")
    }
}

struct WebScreen: UIViewRepresentable {
    let bridge: Bridge
    func makeUIView(context: Context) -> WKWebView { bridge.webView }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
