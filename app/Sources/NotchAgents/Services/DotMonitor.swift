import AppKit
import os
import WebKit

/// Dot's real status ("Active" or whatever it is doing), the same one ChatGPT.app shows at the top of the conversation.
///
/// That status only exists on the server. As with claude.ai conversations, we use the site's internal API from inside a
/// WKWebView you signed in to: the session stays in this app's WebKit storage and the token never leaves the page.
/// The API is undocumented: if it changes or fails, Dot's row goes back to being inferred from the log (`DotRoom`).
@MainActor
final class DotMonitor: NSObject, WKNavigationDelegate {
    var onStatus: ((DotStatus) -> Void)?
    var onAuth: ((Bool) -> Void)?

    private let web: WKWebView
    private let login: LoginWindow
    private var ready = false
    private var loop: Task<Void, Never>?
    private var last: DotStatus?
    private var lastLog = ""
    private static let logger = Logger(subsystem: "io.github.htgabriel.notch-agents", category: "dot")
    private static let base = URL(string: "https://chatgpt.com/robots.txt")!   // lightweight page on the chatgpt.com origin

    override init() {
        let cfg = WKWebViewConfiguration()
        cfg.preferences.javaScriptCanOpenWindowsAutomatically = true
        web = WKWebView(frame: .zero, configuration: cfg)
        login = LoginWindow(url: URL(string: "https://chatgpt.com/auth/login")!, title: "Sign in to ChatGPT — Notch Agents", configuration: cfg)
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
                try? await Task.sleep(nanoseconds: 2_000_000_000)   // only reads what the connection already received; no network traffic
            }
        }
    }

    /// Leaving the page also drops the live connection it keeps.
    func stop() {
        onStatus = nil; onAuth = nil
        loop?.cancel()
        ready = false
        login.close()
        web.navigationDelegate = nil
        web.loadHTMLString("", baseURL: nil)
    }

    func showLogin() { login.show() }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { ready = true }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { retry() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { retry() }
    private func retry() {
        ready = false
        Task { try? await Task.sleep(nanoseconds: 15_000_000_000); guard loop?.isCancelled == false else { return }; web.load(URLRequest(url: Self.base)) }
    }

    // Subscribes to the live state of Dot's room, the same one the app uses to show "Thinking" (format seen in its bundle):
    // websocket from /celsius/ws/user, topic calpico-room-live:<room>, and POST /messaging/rooms/<room>/live, which stays open
    // and says which subscription is valid. The connection is kept in `naLive`; each call only checks that it is up and returns
    // the latest state. `auth: false` only when the site says there is no session; any other failure is an `error` and is retried.
    private static let script = """
    const g = globalThis, now = Date.now();
    const drop = (why, wait) => {
      const l = g.naLive; g.naLive = null; g.naError = why;
      g.naWait = Math.min(Math.max((g.naWait || 1000) * 2, wait || 0), 300000); g.naNext = Date.now() + g.naWait;
      if (l) { try { l.abort.abort(); } catch {} try { l.ws && l.ws.close(); } catch {} }
    };
    const l = g.naLive;
    if (l) {
      const s = l.sub && l.states[l.sub];
      if (s) { g.naWait = 1000; g.naError = null; return { auth: true, room: l.room, threads: s.threads || [] }; }
      if (now - l.started > 30000) drop('no state within 30 s (' + l.stage + ')');
      return { auth: true, error: g.naError || 'connecting' };
    }
    if (now < (g.naNext || 0)) return g.naLogged === false ? { auth: false } : { error: g.naError || 'waiting' };

    const sr = await fetch('/api/auth/session', { cache: 'no-store' });
    if (!sr.ok) { drop('session ' + sr.status); return { error: g.naError }; }
    const session = await sr.json();
    g.naLogged = !!session.accessToken;
    if (!g.naLogged) { g.naNext = now + (fastArg ? 0 : 15000); return { auth: false }; }
    const account = (session.account || {}).id;
    const headers = Object.assign({ Authorization: 'Bearer ' + session.accessToken }, account ? { 'ChatGPT-Account-ID': account } : {});
    const get = async p => {
      const r = await fetch('/backend-api' + p, { cache: 'no-store', headers });
      if (!r.ok) throw new Error(p.split('?')[0] + ' ' + r.status);
      return r.json();
    };
    try {
      const dot = ((await get('/tbo?limit=25&include_room_preview=false')).items || []).find(x => x.is_primary);
      if (!dot || !dot.messaging_room_id) { drop(dot ? 'dot has no room' : 'no primary dot', 300000); return { auth: true, error: g.naError }; }
      const url = (await get('/celsius/ws/user')).websocket_url;
      const room = dot.messaging_room_id, topic = 'calpico-room-live:' + room;
      const live = g.naLive = { room, states: {}, sub: null, started: Date.now(), stage: 'websocket', abort: new AbortController(), ws: new WebSocket(url) };
      const fail = (why, wait) => { if (g.naLive === live) drop(why, wait); };
      const watch = async () => {
        live.stage = 'subscription';
        const r = await fetch('/backend-api/messaging/rooms/' + encodeURIComponent(room) + '/live',
          { method: 'POST', headers: Object.assign({ Accept: 'text/event-stream' }, headers), signal: live.abort.signal });
        if (!r.ok) return fail('live ' + r.status, r.status < 500 && r.status !== 429 && r.status !== 408 ? 300000 : 0);
        live.stage = 'state';
        const reader = r.body.getReader(), dec = new TextDecoder();
        let buf = '';
        for (;;) {
          const { done, value } = await reader.read();
          if (done) return fail('live ended');
          buf += dec.decode(value, { stream: true });
          const lines = buf.split('\\n'); buf = lines.pop();
          for (const line of lines) {
            if (!line.startsWith('data:')) continue;
            try { const m = JSON.parse(line.slice(5)); if (m.type === 'calpico-room-live-ready' && m.room_id === room) live.sub = m.subscription_id; } catch {}
          }
        }
      };
      live.ws.onopen = () => live.ws.send(JSON.stringify([
        { id: 1, command: { type: 'connect', presence: { type: 'presence', state: 'background' } } },
        { id: 2, command: { type: 'subscribe', topic_id: topic } }]));
      live.ws.onclose = e => fail('websocket closed ' + e.code);
      live.ws.onmessage = e => {
        let f; try { f = JSON.parse(e.data); } catch { return; }
        if (!Array.isArray(f)) return;
        for (const m of f) {
          if (m.id === 2) {
            if (m.reply && m.reply.type === 'subscribe') watch().catch(x => fail('live: ' + x.name)); else fail('subscription refused');
          }
          const s = m.type === 'message' && m.topic_id === topic && m.payload && m.payload.payload;
          if (!s || s.room_id !== room) continue;
          if (s.type === 'calpico-room-live-error') { if (!live.sub || s.subscription_id === live.sub) fail(String(s.code)); continue; }
          const old = live.states[s.subscription_id];
          if (s.type === 'calpico-room-live-state' && (!old || s.revision > old.revision)) live.states[s.subscription_id] = s;
        }
      };
      return { auth: true, error: 'connecting' };
    } catch (x) { drop(String(x.message || x.name)); return { auth: true, error: g.naError }; }
    """

    private func poll() async {
        guard ready else { return }
        let result: [String: Any]
        do {
            result = try await web.callAsyncJavaScript(Self.script, arguments: ["fastArg": login.isOpen], in: nil, contentWorld: .defaultClient) as? [String: Any] ?? [:]
        } catch { log("query failed"); return }
        if let auth = result["auth"] as? Bool {
            onAuth?(auth)
            if auth { login.close() }
            else { log("signed out"); last = nil; return }
        }
        guard let room = result["room"] as? String, let threads = result["threads"] as? [[String: Any]] else {
            log(result["error"] as? String ?? "unreadable response"); return
        }
        let now = Date().timeIntervalSince1970 * 1000
        guard let status = DotStatus(room: room, thread: threads.first, previous: last, now: now) else { log("attaching to Dot"); return }
        log(status.working ? (status.needsInput ? "needs you" : "working") : "active")
        last = status
        onStatus?(status)
    }

    // MARK: Conversations outside the app

    private var chats: [String: Bool] = [:]
    private var chatsNext = Date.distantPast

    /// Answers received since the last call: conversation -> is it replying?
    func takeChats() -> [String: Bool] { defer { chats = [:] }; return chats }

    // The same question ChatGPT.app asks about a conversation it isn't streaming itself (format seen in its bundle).
    private static let chatsScript = """
    const opts = { cache: 'no-store', signal: AbortSignal.timeout(8000) };
    const sr = await fetch('/api/auth/session', opts);
    const session = sr.ok ? await sr.json() : {};
    if (!session.accessToken) return { error: 'session ' + sr.status };
    const account = (session.account || {}).id;
    const headers = Object.assign({ Authorization: 'Bearer ' + session.accessToken }, account ? { 'ChatGPT-Account-ID': account } : {});
    const out = { chats: {} };
    await Promise.all(ids.map(async id => {
      try {
        const r = await fetch('/backend-api/conversation/' + encodeURIComponent(id) + '/stream_status', { ...opts, headers });
        if (r.status === 404) out.chats[id] = false;
        else if (!r.ok) out.error = 'stream_status ' + r.status;
        else { const s = (await r.json()).status; if (typeof s === 'string') out.chats[id] = s === 'IS_STREAMING'; else out.error = 'stream_status format'; }
      } catch (x) { out.error = 'stream_status ' + x.name; }
    }));
    return out;
    """

    /// Asks the server in the background, every 10 s at most (every 30 s after an error).
    func checkChats(_ ids: [String]) {
        guard ready, !ids.isEmpty, Date() >= chatsNext else { return }
        chatsNext = Date().addingTimeInterval(10)
        Task {
            let r = try? await web.callAsyncJavaScript(Self.chatsScript, arguments: ["ids": ids], in: nil, contentWorld: .defaultClient) as? [String: Any]
            let answers = r?["chats"] as? [String: Bool] ?? [:]
            chats.merge(answers) { $1 }
            Self.logger.info("ChatGPT conversations: \(answers.count) asked, \(answers.values.filter { $0 }.count) replying")
            guard let error = r == nil ? "query failed" : r?["error"] as? String else { return }
            chatsNext = Date().addingTimeInterval(30)
            Self.logger.notice("ChatGPT conversations: \(error, privacy: .public)")
        }
    }

    /// Only the changes, and never the status text.
    private func log(_ s: String) {
        guard s != lastLog else { return }
        lastLog = s
        Self.logger.notice("Dot status: \(s, privacy: .public)")   // NSLog would print it as <private>
    }
}
