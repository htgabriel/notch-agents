import AppKit
import WebKit

/// claude.ai conversations (app, web and mobile) in the notch.
///
/// There is no official API for this. We use the internal API the site itself consumes, from inside a
/// WKWebView signed in to the account: you sign in yourself in a window of this app, and the session stays
/// in this app's WebKit storage. The API is undocumented: it can change or stop without notice.
@MainActor
final class ChatMonitor: NSObject, WKNavigationDelegate {
    struct Chat: Equatable {
        let uuid: String
        let name: String
        let updated: Double   // ms
        let settled: Double   // when the last reply finished
        let read: Double      // when you last read it
        /// A new turn updates the conversation before the reply settles.
        var generating: Bool { updated - settled > 4000 && Date().timeIntervalSince1970 * 1000 - updated < 20 * 60_000 }
        var unread: Bool { !generating && settled > read + 1000 }
    }

    var onChats: (([Chat]) -> Void)?
    var onFinished: ((Chat) -> Void)?
    var onAuth: ((Bool) -> Void)?

    private let web: WKWebView
    private var org: String?
    private var ready = false
    private var wasGenerating = Set<String>()
    private let login: LoginWindow
    private var loop: Task<Void, Never>?
    private static let base = URL(string: "https://claude.ai/robots.txt")!   // lightweight page on the claude.ai origin

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true   // signing in with Google/Apple opens a popup
        web = WKWebView(frame: .zero, configuration: cfg)
        login = LoginWindow(url: URL(string: "https://claude.ai/login")!, title: "Sign in to claude.ai — Notch Agents", configuration: cfg)
        super.init()
        web.customUserAgent = LoginWindow.safariUA
        web.navigationDelegate = self
        login.onClose = { [weak self] in Task { await self?.poll() } }
    }

    func start() {
        web.load(URLRequest(url: Self.base))
        loop = Task {
            while !Task.isCancelled {
                await poll()
                try? await Task.sleep(nanoseconds: (wasGenerating.isEmpty ? 15 : 3) * 1_000_000_000)
            }
        }
    }

    func stop() {
        onChats = nil; onFinished = nil; onAuth = nil
        loop?.cancel()
        ready = false
        login.close()
        web.navigationDelegate = nil
        web.loadHTMLString("", baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === web { ready = true }
    }

    private static let script = """
    let org = orgArg;
    if (!org) {
      const r = await fetch('/api/organizations');
      if (!r.ok) return { auth: (r.status === 401 || r.status === 403) ? false : null };
      const o = await r.json();
      org = (o.find(x => (x.capabilities || []).includes('chat')) || o[0] || {}).uuid;
      if (!org) return { auth: false };
    }
    const r = await fetch(`/api/organizations/${org}/chat_conversations_v2?limit=15&offset=0&archived=false&consistency=eventual`);
    if (!r.ok) return { auth: (r.status === 401 || r.status === 403) ? false : null };
    const j = await r.json();
    const ms = t => t ? Date.parse(t) || 0 : 0;
    return { auth: true, org, chats: (j.data || []).map(c => ({
      uuid: c.uuid, name: c.name || 'Untitled conversation',
      updated: ms(c.updated_at), settled: ms(c.last_settled_at), read: ms(c.last_read_at) })) };
    """

    private func poll() async {
        guard ready else { return }
        guard let result = try? await web.callAsyncJavaScript(Self.script, arguments: ["orgArg": org ?? NSNull()],
                                                              in: nil, contentWorld: .defaultClient) as? [String: Any]
        else { return }
        guard let auth = result["auth"] as? Bool else { return }   // transient error: try again later
        onAuth?(auth)
        guard auth else { org = nil; onChats?([]); return }
        org = result["org"] as? String
        let chats: [Chat] = (result["chats"] as? [[String: Any]] ?? []).compactMap { c in
            guard let uuid = c["uuid"] as? String else { return nil }
            let n = { (k: String) in (c[k] as? NSNumber)?.doubleValue ?? 0 }
            return Chat(uuid: uuid, name: c["name"] as? String ?? "", updated: n("updated"), settled: n("settled"), read: n("read"))
        }
        let now = Set(chats.filter(\.generating).map(\.uuid))
        for c in chats where wasGenerating.contains(c.uuid) && !c.generating { onFinished?(c) }
        wasGenerating = now
        onChats?(chats)
    }

    func showLogin() { login.show() }
    func closeLogin() { login.close() }

    /// Opens the conversation in the Claude app or, without it, in the browser.
    static func open(uuid: String) {
        let app = URL(string: "claude://claude.ai/chat/\(uuid)")!
        if NSWorkspace.shared.urlForApplication(toOpen: app) != nil, NSWorkspace.shared.open(app) { return }
        NSWorkspace.shared.open(URL(string: "https://claude.ai/chat/\(uuid)")!)
    }
}
