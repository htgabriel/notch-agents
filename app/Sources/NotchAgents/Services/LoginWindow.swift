import AppKit
import WebKit

/// A window where you sign in to a site yourself. The app never sees what you type; it only uses the session WebKit stores.
@MainActor
final class LoginWindow: NSObject, WKUIDelegate, NSWindowDelegate {
    static let safariUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    var onClose: (() -> Void)?
    var isOpen: Bool { window != nil }
    private static var openCount = 0
    static var anyOpen: Bool { openCount > 0 }

    private let url: URL
    private let title: String
    private let configuration: WKWebViewConfiguration
    private var window: NSWindow?
    private var web: WKWebView?
    private var popups: [NSWindow] = []

    init(url: URL, title: String, configuration: WKWebViewConfiguration) {
        self.url = url; self.title = title; self.configuration = configuration
    }

    /// Signs out of the given sites in this app only (nil: of every site, including the Google or Apple sign-in used on the way).
    static func forget(_ sites: [String]?) async {
        let store = WKWebsiteDataStore.default(), types = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: types)
        await store.removeData(ofTypes: types, for: records.filter { r in
            sites?.contains { r.displayName == $0 || r.displayName.hasSuffix("." + $0) } ?? true
        })
    }

    func show() {
        if let w = window { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let (w, view) = make(NSSize(width: 480, height: 720), title, configuration)
        w.delegate = self
        window = w; web = view
        Self.openCount += 1
        view.load(URLRequest(url: url))
    }

    func close() {
        popups.forEach { $0.close() }
        popups = []
        window?.close()
    }

    private func make(_ size: NSSize, _ title: String, _ configuration: WKWebViewConfiguration) -> (NSWindow, WKWebView) {
        let view = WKWebView(frame: NSRect(origin: .zero, size: size), configuration: configuration)
        view.customUserAgent = Self.safariUA
        view.uiDelegate = self
        let w = NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = title
        w.contentView = view
        w.isReleasedWhenClosed = false
        w.level = .floating      // the app isn't in the Dock: behind another window, this one would get lost
        w.center()
        // Next to the notch panel (480 wide), which opens at the top center and would cover the buttons.
        if let area = w.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            let x = min(area.midX + 264, area.maxX - w.frame.width - 12)
            w.setFrameOrigin(NSPoint(x: x, y: area.midY - w.frame.height / 2))
        }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        return (w, view)
    }

    // Sign-in popups (Google, Apple): without this, WebKit blocks them and the site shows a sign-in error.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let (w, view) = make(NSSize(width: 500, height: 680), "Sign in — Notch Agents", configuration)
        popups.append(w)
        return view
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let w = webView.window else { return }
        popups.removeAll { $0 === w }
        w.close()
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        web?.stopLoading()
        window = nil; web = nil
        Self.openCount -= 1
        onClose?()
    }
}
