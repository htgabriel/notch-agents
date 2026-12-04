import AppKit
import Foundation

@MainActor
final class Store: ObservableObject {
    @Published var sessions: [Session] = []
    @Published var connected = false
    @Published var expanded = false
    @Published var replyingTo: String? = nil
    @Published var notice: String? = nil
    @Published var confirmingStop: String? = nil          // session whose row is asking whether to end it
    @Published private(set) var stopping: Set<String> = [] // sessions being ended right now

    @Published var showSettings = false
    @Published private(set) var config = Config.load()

    /// Off: the notch disappears (only the screen's black cutout remains), never opens by itself and plays no sound. Clicking it opens the panel to switch it back on.
    @Published var power = UserDefaults.standard.object(forKey: "notchPower") as? Bool ?? true {
        didSet { UserDefaults.standard.set(power, forKey: "notchPower") }
    }
    /// Muted: agents still show, but new pending requests and deliveries don't open the panel or play a sound.
    @Published var muted = UserDefaults.standard.bool(forKey: "notchMuted") {
        didSet { UserDefaults.standard.set(muted, forKey: "notchMuted") }
    }
    private var alertsOn: Bool { power && !muted }

    func togglePower() {
        power.toggle()
        if !power { replyingTo = nil; setExpanded(false) }
    }

    /// Opening the app from Applications/Spotlight/Dock while it is already running: switches it back on if it was off.
    func powerOn() {
        guard !power else { return }
        power = true
    }

    /// A click on the switched-off notch opens the panel (with just the power button). Hovering opens nothing while it is off.
    func tapNotch() {
        guard !power else { return }
        hovering = true
        setExpanded(true)
    }
    private var hovering = false
    private var collapseTask: Task<Void, Never>?
    private var openTask: Task<Void, Never>?

    var activeCount: Int { sessions.filter { $0.isActive }.count }
    var pendingCount: Int { sessions.filter { $0.pending != nil }.count }
    var hasError: Bool { sessions.contains { $0.status == "error" } }

    // MARK: Seen sessions

    /// Stopped sessions you have already seen (id -> when they stopped). Seen = moves down to "Earlier" and doesn't
    /// light the indicator; it counts again once the session works and stops again.
    @Published private(set) var seen: [String: Double] = [:]

    private func stoppedAt(_ s: Session) -> Double { s.idleSince ?? s.updatedAt }
    func isSeen(_ s: Session) -> Bool { seen[s.id] == stoppedAt(s) }
    func markSeen(_ s: Session) {
        guard !s.isActive, s.pending == nil, !isSeen(s) else { return }
        seen[s.id] = stoppedAt(s)
    }
    func isPrevious(_ s: Session, cutoff: Double) -> Bool {
        s.isPrevious(cutoff: cutoff) || (!s.isActive && s.pending == nil && isSeen(s))
    }

    /// Claude app conversations: if you focused the session after it stopped, or have it open in front, you have seen it.
    private func watchDesktopFocus() async {
        while true {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            let waiting = sessions.filter { $0.source == "mac" && $0.status == "idle" && !isSeen($0) }
            guard !waiting.isEmpty else { continue }
            let focus = await Task.detached { LocalSession.desktopFocus() }.value
            let claudeInFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.anthropic.claudefordesktop"
            let onScreen = focus.max { $0.value < $1.value }?.key
            for s in waiting {
                if let f = focus[s.id], f > stoppedAt(s) { markSeen(s) }
                else if claudeInFront, s.id == onScreen { markSeen(s) }
            }
        }
    }

    func start() {
        Task {
            await Task.detached { LocalSession.warm() }.value   // first read of the Claude app's sessions, off the main thread
            await listen()
        }
        Task { await watchDesktopFocus() }
        if config.feed { Task { await watchFeed() } }
        if config.chats { startChats() }
        if config.openai { openAITask = Task { await watchOpenAI() } }
    }

    // MARK: Settings

    /// Writes a preference to config.json and applies it. False if the file couldn't be written: then nothing changes.
    private func save(_ key: String, _ value: Bool, _ field: WritableKeyPath<Config, Bool>) -> Bool {
        guard config[keyPath: field] != value else { return true }
        do { try Config.save(key, value) } catch {
            NSLog("notch-agents: couldn't write the config: \(error.localizedDescription)")
            flash("Couldn't write \(Config.path.path)")
            return false
        }
        config[keyPath: field] = value
        return true
    }

    struct Machine: Identifiable {
        let source: String
        let lastSeen: Double   // ms; 0 = never
        var id: String { source }
        var name: String { source == "mac" ? "This Mac" : source == "vps" ? "Collector's machine (vps)" : source }
    }

    /// Machines that have sent sessions (source -> last activity, ms). Kept here because the collector forgets finished sessions.
    @Published private var machinesSeen = UserDefaults.standard.dictionary(forKey: "machinesSeen") as? [String: Double] ?? [:]
    /// Machines taken out of this notch. They share one token, so the collector can't refuse just one of them.
    @Published private(set) var removedMachines = Set(UserDefaults.standard.stringArray(forKey: "removedMachines") ?? []) {
        didSet { UserDefaults.standard.set(removedMachines.sorted(), forKey: "removedMachines") }
    }
    private var collectorSessions: [Session] = []   // everything the collector sent, removed machines included

    var machines: [Machine] {
        Set(machinesSeen.keys).union(config.sshHosts.keys).union(removedMachines).union(["mac"])
            .map { Machine(source: $0, lastSeen: machinesSeen[$0] ?? 0) }
            .sorted { ($0.source == "mac" ? 0 : 1, $0.source) < ($1.source == "mac" ? 0 : 1, $1.source) }
    }

    func removeMachine(_ source: String) { removedMachines.insert(source); apply(collectorSessions) }
    func restoreMachine(_ source: String) { removedMachines.remove(source); apply(collectorSessions) }

    private func recordMachines(_ all: [Session]) {
        var seen = machinesSeen
        for s in all { seen[s.source] = max(seen[s.source] ?? 0, s.updatedAt) }
        guard seen != machinesSeen else { return }
        machinesSeen = seen
        UserDefaults.standard.set(seen, forKey: "machinesSeen")
    }

    func setOpenAI(_ on: Bool) {
        guard save("openai", on, \.openai) else { return }
        openAITask?.cancel()
        openAITask = nil
        if on { openAITask = Task { await watchOpenAI() }; return }
        dotMonitor?.stop()
        dotMonitor = nil; dotAuth = nil; dotStatus = nil
        openAIAll = []; openAIPrimed = false
        showOpenAI()
    }

    func disconnectDot() {
        guard save("dotStatus", false, \.dotStatus) else { return }
        dotMonitor?.stop()
        dotMonitor = nil; dotAuth = nil; dotStatus = nil
        forget(["chatgpt.com", "openai.com"])
    }

    func disconnectChats() {
        guard save("chats", false, \.chats) else { return }
        chatMonitor?.stop()
        chatMonitor = nil; chatAuth = nil
        lastChats = []; chatsPrimed = false
        rebuildChats()
        forget(["claude.ai", "claude.com", "anthropic.com"])
    }

    /// With no account left, the Google or Apple session used to sign in goes too.
    private func forget(_ sites: [String]) {
        let all = !config.chats && !config.dotStatus
        Task { await LoginWindow.forget(all ? nil : sites) }
    }

    // MARK: Codex, ChatGPT and Dot

    private static let chatGPTApp = "com.openai.codex"
    private var openAIAll: [Session] = []
    private var openAISessions: [Session] = []
    private var openAIPrimed = false
    private var openAITask: Task<Void, Never>?
    private var hiddenOpenAI: [String: Double] = UserDefaults.standard.dictionary(forKey: "hiddenOpenAI") as? [String: Double] ?? [:]

    /// Reads the local files every 3 s while something is working or ChatGPT is in front; otherwise, every 6 s.
    private func watchOpenAI() async {
        let reader = OpenAIReader()
        while !Task.isCancelled {
            let appRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.chatGPTApp).isEmpty
            let read = await reader.read(appRunning: appRunning, dotStatus: dotStatus, streaming: dotMonitor?.takeChats() ?? [:])
            guard !Task.isCancelled else { return }   // turned off during the read
            applyOpenAI(read)
            dotMonitor?.checkChats(await reader.unknownChats())
            guard !Task.isCancelled else { return }
            if config.dotStatus, dotMonitor == nil, openAIAll.contains(where: { $0.source == "dot" || $0.id.hasPrefix("chatgpt:") }) { startDot() }
            let inFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.chatGPTApp
            let busy = inFront || openAISessions.contains(where: \.isActive)
            try? await Task.sleep(nanoseconds: (busy ? 3 : 6) * 1_000_000_000)
        }
    }

    // Real status of Dot and of ChatGPT conversations outside the app: only once one of them shows up in the list,
    // so people who don't use them never see a sign-in prompt.
    @Published private(set) var dotAuth: Bool?   // nil: not asked or not answered yet
    var dotLoginNeeded: Bool { dotAuth == false }
    private var dotMonitor: DotMonitor?
    private var dotStatus: DotStatus?
    private var dotNotified: [String: Double] = [:]   // last Dot message already alerted (or seen)

    private func startDot() {
        let m = DotMonitor()
        dotMonitor = m
        m.onAuth = { [weak self] ok in
            guard let self else { return }
            if self.dotAuth != ok { self.dotAuth = ok }
            if !ok { self.dotStatus = nil }
        }
        m.onStatus = { [weak self] in self?.dotStatus = $0 }
        m.start()
    }

    /// Also turns the service on, if it was off. Dot's row comes from ChatGPT's local files, so those go on too.
    func loginToDot() {
        guard save("dotStatus", true, \.dotStatus) else { return }
        if !config.openai { setOpenAI(true) }
        guard config.openai else { return }
        if dotMonitor == nil { startDot() }
        setExpanded(false)
        dotMonitor?.showLogin()
    }

    private func applyOpenAI(_ new: [Session]) {
        let before = Dictionary(openAIAll.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let inFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.chatGPTApp
        // With ChatGPT in front, the conversation you touched last is the one on screen: you have seen the reply.
        if inFront, let s = new.max(by: { $0.turnStart < $1.turnStart }) { markSeen(s) }
        // A ChatGPT or Dot reply while the app is in the background: alert, as with claude.ai conversations.
        let finished = openAIPrimed && !inFront && new.contains { s in
            guard s.source != "codex", s.status == "idle" else { return false }
            guard let old = before[s.id] else { return s.source == "dot" }
            // Dot with its real status: alert when it stops, if it sent a message you haven't seen yet.
            if s.source == "dot", dotStatus?.valid(at: Date().timeIntervalSince1970 * 1000) == true {
                return s.lastMessage != Session.unanswered && s.updatedAt > (dotNotified[s.id] ?? old.updatedAt)
            }
            // Inferred: only a new message alerts. No longer counting as "working" because time ran out isn't news.
            return s.source == "dot" ? s.updatedAt > old.updatedAt : old.isActive
        }
        for s in new where s.source == "dot" && (s.status == "idle" || !openAIPrimed) { dotNotified[s.id] = s.updatedAt }
        openAIAll = new
        openAIPrimed = true
        showOpenAI()
        guard finished, alertsOn else { return }
        NSSound(named: "Glass")?.play()
        setExpanded(true)
        collapseSoon(after: 6)
    }

    /// A dismissed row stays hidden until it has news.
    private func showOpenAI() {
        openAISessions = openAIAll.filter { s in s.isActive || (hiddenOpenAI[s.id] ?? 0) < s.updatedAt }
        merge()
    }

    // MARK: Feed: pending items and deliveries

    /// Feed alerts on screen right now (new pending item, new delivery). They vanish by themselves, along with the panel they opened.
    @Published private(set) var feedAlerts: [FeedAlert] = []
    private var feedSeen = FeedSeenFile.read()
    private var feedFailing = false

    /// Reads `GET /feed` every 15 s. Network down, 401, 404 (collector without a feed) or unreadable response: changes nothing, alerts nothing.
    private func watchFeed() async {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 10
        let session = URLSession(configuration: cfg)
        while true {
            do {
                let (data, response) = try await session.data(for: request("/feed"))
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard code == 200 else { throw URLError(.badServerResponse) }
                let feed = try JSONDecoder().decode(Feed.self, from: data)
                if feedFailing { NSLog("notch-agents: feed is back"); feedFailing = false }
                applyFeed(feed)
            } catch {
                if !feedFailing { NSLog("notch-agents: feed unavailable: \(error.localizedDescription)"); feedFailing = true }
            }
            try? await Task.sleep(nanoseconds: 15_000_000_000)
        }
    }

    private func applyFeed(_ feed: Feed) {
        let before = feedSeen
        let alerts = FeedTracker.update(&feedSeen, with: feed, now: Date().timeIntervalSince1970 * 1000)
        if feedSeen != before { FeedSeenFile.write(feedSeen) }
        guard !alerts.isEmpty else { return }
        NSLog("notch-agents: feed alert: \(alerts.map { "\($0.kind == .pending ? "pending" : "delivery") \($0.id)" }.joined(separator: ", "))")
        guard alertsOn else { return }
        feedAlerts = alerts
        NSSound(named: alerts.contains { $0.kind == .pending } ? "Glass" : "Hero")?.play()
        setExpanded(true)
        feedAlertsTask?.cancel()
        feedAlertsTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard let self, !Task.isCancelled else { return }
            self.feedAlerts = []
            self.collapseSoon(after: 0.1)
        }
        collapseSoon(after: 8)
    }
    private var feedAlertsTask: Task<Void, Never>?

    // MARK: claude.ai conversations

    @Published private(set) var chatAuth: Bool?   // nil: not asked or not answered yet
    var chatLoginNeeded: Bool { chatAuth == false }
    private var agentSessions: [Session] = []
    private var chatSessions: [Session] = []
    private var chatMonitor: ChatMonitor?
    private var hiddenChats: [String: Double] = UserDefaults.standard.dictionary(forKey: "hiddenChats") as? [String: Double] ?? [:]

    private func startChats() {
        let m = ChatMonitor()
        chatMonitor = m
        m.onAuth = { [weak self] ok in
            guard let self else { return }
            if self.chatAuth != ok { self.chatAuth = ok }
            if ok { m.closeLogin() }
        }
        m.onChats = { [weak self] chats in
            guard let self else { return }
            self.lastChats = chats
            // The server marks a conversation as read if its page was open when the reply finished, even with
            // nobody looking. So we keep track here of how far you have seen (`chatAcks`): a reply that finishes
            // after that stays as "Reply ready" until you open it from the notch, dismiss it or send another message.
            for c in chats {
                if c.generating { self.chatAcks[c.uuid] = c.settled }                      // you just wrote in it
                else if self.chatAcks[c.uuid] == nil { self.chatAcks[c.uuid] = self.chatsPrimed ? 0 : c.settled }
            }
            self.chatsPrimed = self.chatAuth == true   // signed out, the list is empty: the first real one still isn't news
            UserDefaults.standard.set(self.chatAcks, forKey: "chatAcks")
            self.rebuildChats()
        }
        m.onFinished = { [weak self] _ in
            guard let self, self.alertsOn else { return }
            NSSound(named: "Glass")?.play()
            self.setExpanded(true)
            self.collapseSoon(after: 6)
        }
        m.start()
    }

    private var lastChats: [ChatMonitor.Chat] = []
    private var chatsPrimed = false
    private var chatAcks: [String: Double] = UserDefaults.standard.dictionary(forKey: "chatAcks") as? [String: Double] ?? [:]

    private func rebuildChats() {
        let now = Date().timeIntervalSince1970 * 1000
        chatSessions = lastChats.compactMap { c -> Session? in
            if let hidden = hiddenChats[c.uuid], hidden >= c.updated { return nil }
            let unread = !c.generating && (c.unread || c.settled > (chatAcks[c.uuid] ?? .infinity) + 1000)
            // Shown: replying, with a reply ready from the last day, or touched in the last 3 h.
            guard c.generating || (unread && now - c.settled < 24 * 3600_000) || now - c.updated < 3 * 3600_000 else { return nil }
            return Session.chat(c, unread: unread)
        }
        merge()
    }

    private func ackChat(_ uuid: String) {
        guard let c = lastChats.first(where: { $0.uuid == uuid }) else { return }
        chatAcks[uuid] = c.settled
        UserDefaults.standard.set(chatAcks, forKey: "chatAcks")
        rebuildChats()
    }

    /// Also turns the service on, if it was off.
    func loginToChats() {
        guard save("chats", true, \.chats) else { return }
        if chatMonitor == nil { startChats() }
        setExpanded(false)
        chatMonitor?.showLogin()
    }

    private func merge() {
        let all = (agentSessions + chatSessions + openAISessions).sorted(by: Session.before)
        if all != sessions { sessions = all }
    }

    /// Collapses a panel that opened by itself, unless the mouse is over it.
    private func collapseSoon(after seconds: Double) {
        guard !hovering else { return }
        collapseTask?.cancel()
        collapseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard let self, !Task.isCancelled, !self.hovering, self.replyingTo == nil else { return }
            self.setExpanded(false)
        }
    }

    // MARK: SSE

    private func listen() async {
        while true {
            do {
                var req = request("/events")
                req.timeoutInterval = 3600
                let cfg = URLSessionConfiguration.default
                cfg.timeoutIntervalForRequest = 60      // the collector pings every 20 s
                cfg.timeoutIntervalForResource = .infinity
                let (bytes, response) = try await URLSession(configuration: cfg).bytes(for: req)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    throw URLError(.userAuthenticationRequired)
                }
                connected = true
                for try await line in bytes.lines {
                    guard line.hasPrefix("data: "), let data = line.dropFirst(6).data(using: .utf8),
                          let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { continue }
                    apply(snap.sessions)
                }
            } catch {
                NSLog("notch-agents: connection lost: \(error.localizedDescription)")
            }
            connected = false
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    // Titles of local conversations (as given by the Claude app or Claude Code), looked up on demand.
    private var localTitles: [String: (title: String?, at: Date)] = [:]

    func title(for s: Session) -> String {
        guard s.source == "mac", s.label == nil else { return s.title }
        if let c = localTitles[s.id], c.title != nil || Date().timeIntervalSince(c.at) < 30 { return c.title ?? s.title }
        let found = LocalSession.desktop(cliId: s.id)?.title ?? LocalSession.process(cliId: s.id)?.name
        localTitles[s.id] = (found, Date())
        return found ?? s.title
    }

    private func apply(_ all: [Session]) {
        collectorSessions = all
        recordMachines(all)
        // A removed machine's permission request would wait here unseen: dropping the session sends it back to that machine's own dialog.
        for s in all where s.pending != nil && removedMachines.contains(s.source) {
            let req = request("/sessions/\(s.id)", method: "DELETE")
            Task { _ = try? await URLSession.shared.data(for: req) }
        }
        let new = all.filter { !removedMachines.contains($0.source) }
        let oldPending = Set(sessions.compactMap { $0.pending?.id })
        let fresh = new.contains { p in p.pending.map { !oldPending.contains($0.id) } ?? false }
        agentSessions = new
        merge()
        if fresh && alertsOn {
            NSSound(named: "Glass")?.play()
            setExpanded(true)
            collapseSoon(after: 8)   // opens to alert, then collapses; the yellow indicator stays
        } else if !oldPending.isEmpty, pendingCount == 0, !hovering {
            hover(false)   // pending request settled outside the panel: collapse by itself
        }
    }

    // MARK: Hover and expansion

    func hover(_ inside: Bool) {
        hovering = inside
        collapseTask?.cancel()
        openTask?.cancel()
        if inside {
            // Hover intent: only opens if the mouse stays on the notch; passing over it on the way elsewhere doesn't.
            guard !expanded, power else { return }
            openTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard let self, !Task.isCancelled, self.hovering else { return }
                self.setExpanded(true)
            }
            return
        }
        guard expanded else { return }
        collapseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard let self, !Task.isCancelled, !self.hovering,
                  self.replyingTo == nil else { return }
            self.setExpanded(false)
        }
    }

    /// Called before expanding, so the window grows (without animation) before SwiftUI animates.
    var onWillExpand: (() -> Void)?
    private var wantExpanded = false

    func setExpanded(_ value: Bool) {
        guard wantExpanded != value else { return }
        wantExpanded = value
        guard value else { expanded = false; confirmingStop = nil; return }
        showSettings = false   // always opens on the sessions
        onWillExpand?()
        // Only change the state once the window has grown; otherwise the content's repositioning joins
        // the same animation and the panel seems to come out of the middle instead of the notch.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self, self.wantExpanded, !self.expanded else { return }
            self.expanded = true
        }
    }

    // MARK: Actions

    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil) -> URLRequest {
        let base = config.url.hasSuffix("/") ? String(config.url.dropLast()) : config.url
        var req = URLRequest(url: URL(string: base + path)!)
        req.httpMethod = method
        req.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    private func send(_ path: String, method: String = "POST", body: [String: Any] = [:], onMode: ((String) -> Void)? = nil) {
        let req = request(path, method: method, body: method == "POST" ? body : nil)
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: req)
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                if code >= 300 { self.flash("Failed (\(code))"); return }
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let mode = obj["mode"] as? String { onMode?(mode) }
            } catch {
                self.flash("Can't reach the collector")
            }
        }
    }

    func decide(_ s: Session, allow: Bool) {
        send("/sessions/\(s.id)/decision", body: ["behavior": allow ? "allow" : "deny"])
    }

    /// Answers a question with options: `answers` is question -> chosen label(s).
    func answer(_ s: Session, _ answers: [String: String]) {
        send("/sessions/\(s.id)/decision", body: ["behavior": "allow", "answers": answers])
    }

    /// Ends the session's process on its own machine and removes the row. Only call this after confirmation.
    func stop(_ s: Session) {
        confirmingStop = nil
        guard !stopping.contains(s.id) else { return }
        stopping.insert(s.id)
        Task {
            let outcome = await kill(s)
            stopping.remove(s.id)
            switch outcome {
            case .ended:
                send("/sessions/\(s.id)", method: "DELETE")
                flash("Session ended")
            case .notFound:
                // No process and silent for a while: it had already died without telling the collector. If it was active recently,
                // it runs somewhere we can't see (e.g. WSL on a PC): ask it to stop at its next action instead.
                let last = sessions.first { $0.id == s.id }?.updatedAt ?? s.updatedAt
                if Date().timeIntervalSince1970 * 1000 - last > 10 * 60_000 {
                    send("/sessions/\(s.id)", method: "DELETE")
                    flash("The process was already gone; removed from the list")
                } else {
                    send("/sessions/\(s.id)/stop") { _ in self.flash("Process not found; it will stop at the agent's next action") }
                }
            case .survived: flash("The process resisted and is still running")
            case .unreachable: flash("Couldn't reach the machine (\(s.source)); nothing was ended")
            }
        }
    }

    private func kill(_ s: Session) async -> SessionTerminator.Outcome {
        switch s.source {
        case "mac": return await SessionTerminator.local(id: s.id)
        case "vps":
            // The agent may run as another user (the transcript's owner); that takes passwordless sudo.
            guard let path = s.transcriptPath, let host = config.sshHost ?? s.host else { return .unreachable }
            let p = "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            return await SessionTerminator.remote(id: s.id, host: host, command: "if [ -O \(p) ]; then python3 -; else u=$(sudo -n stat -c %U \(p)) && sudo -n -H -u \"$u\" python3 -; fi")
        default:
            guard let host = config.sshHosts[s.source] else { return .unreachable }
            return await SessionTerminator.remote(id: s.id, host: host, command: s.onWindows ? "python -" : "python3 -")
        }
    }

    func reply(_ s: Session, text: String) {
        replyingTo = nil
        send("/sessions/\(s.id)/reply", body: ["text": text]) { [weak self] mode in
            self?.flash(mode == "resumed" ? "Session resumed" : "Will be delivered when the current turn ends")
        }
    }

    func dismiss(_ s: Session) {
        if s.provider != .claude {
            hiddenOpenAI[s.id] = s.updatedAt
            UserDefaults.standard.set(hiddenOpenAI, forKey: "hiddenOpenAI")
            showOpenAI()
            return
        }
        if let uuid = s.chatUUID {   // conversation: only hidden here, until it has news
            hiddenChats[uuid] = s.updatedAt
            UserDefaults.standard.set(hiddenChats, forKey: "hiddenChats")
            ackChat(uuid)
            return
        }
        send("/sessions/\(s.id)", method: "DELETE")
    }

    func flash(_ text: String) {
        notice = text
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self?.notice == text { self?.notice = nil }
        }
    }

    /// Mac: goes to the conversation. Collector's machine: opens a terminal that follows the turn live (read-only). Others: resumes over ssh.
    func open(_ s: Session) {
        markSeen(s)   // opened from the notch: seen
        if let link = s.openAILink {
            if NSWorkspace.shared.urlForApplication(toOpen: link) != nil, NSWorkspace.shared.open(link) { return }
            flash("Couldn't find the ChatGPT app to open the conversation")
            return
        }
        if let uuid = s.chatUUID { ChatMonitor.open(uuid: uuid); ackChat(uuid); return }
        if s.source == "cloud" {
            NSWorkspace.shared.open(URL(string: "https://claude.ai/code")!)
            return
        }
        let quote: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let script: String
        if s.source == "vps" {
            // Only follows the turn's transcript, without touching it. If it belongs to another user, reads it through passwordless sudo.
            guard let path = s.transcriptPath else { flash("No transcript to follow yet"); return }
            let host = config.sshHost ?? s.host ?? "vps"
            let tz = quote(TimeZone.current.identifier)
            // login shell: node from nvm and the like is only in PATH this way
            let inner = "p=\(quote(path)); w=\"$HOME/.local/share/notch-agents/collector/watch.js\"; [ -f \"$w\" ] || w=/opt/notch-agents/collector/watch.js; "
                + "if [ -r \"$p\" ]; then TZ=\(tz) exec node \"$w\" \"$p\"; else exec sudo -n -u \"$(sudo -n stat -c %U \"$p\")\" env TZ=\(tz) node \"$w\" \"$p\"; fi"
            let remote = "exec \"${SHELL:-/bin/sh}\" -lc \(quote(inner))"
            let title = s.title.filter { $0.isLetter || $0.isNumber || "-_. ".contains($0) }
            script = "#!/bin/zsh\nprintf '\\e]0;\(title) — following\\a'\nexec ssh -t \(quote(host)) \(quote(remote))\n"
        } else if s.source != "mac" {
            // Another machine: resumes the session in a terminal over ssh. On Windows, the remote shell must be PowerShell.
            guard let host = config.sshHosts[s.source] else { flash("No ssh host configured for \(s.source)"); return }
            let ps: (String) -> String = { "'" + $0.replacingOccurrences(of: "'", with: "''") + "'" }
            let remote = s.onWindows
                ? "Set-Location -LiteralPath \(ps(s.cwd ?? "~")); claude --resume \(ps(s.id))"
                : "exec \"${SHELL:-/bin/sh}\" -lc " + quote("cd \(quote(s.cwd ?? ".")) && claude --resume \(quote(s.id))")
            script = "#!/bin/zsh\nexec ssh -t \(quote(host)) \(quote(remote))\n"
        } else {
            // Local session: goes straight to the conversation, in the Claude app or in the terminal where it is open.
            if let d = LocalSession.desktop(cliId: s.id), LocalSession.openInDesktop(d) { return }
            if let p = LocalSession.process(cliId: s.id), LocalSession.focusTerminal(of: p.pid) { return }
            // Not open anywhere: resume it in a new terminal.
            script = "#!/bin/zsh\ncd \(quote(s.cwd ?? NSHomeDirectory())) && claude --resume \(quote(s.id))\n"
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("notch-\(s.id.prefix(8)).command")
        do {
            try script.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            NSWorkspace.shared.open(file)
        } catch {
            flash("Couldn't open the terminal")
        }
    }
}
