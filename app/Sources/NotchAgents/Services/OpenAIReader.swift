import Foundation
import SQLite3

// Codex sessions, ChatGPT conversations and Dot in the notch.
//
// Everything comes from files ChatGPT.app and Codex already write on this Mac, opened read-only: no sign-in,
// cookie, token or network. These are internal formats (as of the December 2026 version): if they change, the
// rows disappear from the panel and the rest of the app keeps working.
//   Codex    ~/.codex/state_N.sqlite (list) + each session's .jsonl rollout (state)
//   ChatGPT  ~/.codex/sqlite/codex.db: `local_thread_catalog` (list) and `active_chat_turns` (replying now, in the app only;
//            for conversations on the web or the phone, `DotMonitor` asks the server)
//   Dot      ~/Library/Logs/com.openai.codex: send and receive events, without the message text

/// State of a Codex session, built line by line from its rollout.
struct CodexTurn: Equatable {
    var running = false
    var failed = false
    var started: Double?     // ms
    var ended: Double?       // ms
    var tool: String?
    var message: String?

    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static func ms(_ s: String) -> Double? { iso.date(from: s).map { $0.timeIntervalSince1970 * 1000 } }

    /// Only these lines change the state; the others (tool output, sometimes huge) aren't even decoded.
    private static let markers = ["task_started", "task_complete", "turn_aborted", "function_call", "custom_tool_call",
                                  "local_shell_call", "\"assistant\""].map { Data($0.utf8) }

    mutating func feed(_ line: Data) {
        guard Self.markers.contains(where: { line.range(of: $0) != nil }),
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let p = obj["payload"] as? [String: Any], let type = p["type"] as? String else { return }
        let at = (obj["timestamp"] as? String).flatMap(Self.ms)
        switch (obj["type"] as? String, type) {
        case ("event_msg", "task_started"):
            self = CodexTurn(running: true, started: at)
        case ("event_msg", "task_complete"):
            running = false; ended = at; tool = nil
            failed = p["error"].map { !($0 is NSNull) } ?? false
            if let m = p["last_agent_message"] as? String, !m.isEmpty { message = m }
        case ("event_msg", "turn_aborted"):
            running = false; ended = at; tool = nil; message = "Interrupted"
        case ("response_item", "function_call"), ("response_item", "custom_tool_call"):
            tool = p["name"] as? String
        case ("response_item", "local_shell_call"):
            tool = "shell"
        case ("response_item", "message") where p["role"] as? String == "assistant":
            let text = (p["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: " ")
            if !text.isEmpty { message = text; tool = nil }
        default: break
        }
    }
}

/// Dot's status as reported by the server (`DotMonitor`).
struct DotStatus: Equatable {
    let room: String
    let working: Bool
    let needsInput: Bool
    let text: String     // what it is doing, as shown in the app
    let since: Double    // ms: since when it has been like this
    let at: Double       // ms: when it was read
    func valid(at now: Double) -> Bool { now - at < 45_000 }
}

extension DotStatus {
    /// `thread`: the live state of its conversation, read the way the app reads it: it is working when `is_active` is true.
    /// `nil`: the server is still attaching to it, so there is no way to tell.
    init?(room: String, thread: [String: Any]?, previous: DotStatus?, now: Double) {
        let state = thread?["stream_state"] as? String
        guard thread == nil || state == "attached" else { return nil }
        let activity = thread?["activity_status"] as? [String: Any]
        let type = (activity?["status_type"] as? String ?? "").lowercased()
        let on = thread?["is_active"] as? Bool == true && !["paused", "adminpaused", "ready"].contains(type)
        let label = (activity?["status_label"] as? String ?? "").oneLine
        let names = ["working": "Working…", "searching": "Searching…", "creating": "Creating…", "payment": "Payment", "needs input": "Needs you"]
        self.init(room: room, working: on, needsInput: on && type == "needs input",
                  text: !on ? "" : label.isEmpty || label.lowercased() == type ? names[type] ?? "Thinking…" : label,
                  since: previous.flatMap { $0.room == room && $0.working == on ? $0.since : nil } ?? now, at: now)
    }
}

/// Dot's state, from ChatGPT.app's log. The log has no text, only what happened and when.
/// The true "working" state only comes from the server (`DotStatus`, signed in). Without it, we infer it from the rhythm of
/// the conversation: Dot replies within seconds ("I'll fix that"), works, and sends another message at the end. Measured over
/// 65 sends (Dec 2026): first reply within 15 s in 58; of those, 42 had another message later, 41 of them within 10 min.
struct DotRoom: Equatable {
    var running = false
    var sent: Double?        // ms: your last message from this Mac
    var replied: Double?     // ms: last message received from Dot
    var unanswered = false   // the app gave up waiting for the reply
    private(set) var acked: Double?   // ms: the quick reply that only says it has started
    private var request: String?
    private var confirmed = false

    static let ackWindow = 30_000.0       // a reply within this window is only the acknowledgement
    static let workLimit = 600_000.0      // no other message by then: that reply was already the answer

    /// Still in progress at `now`?
    func working(at now: Double) -> Bool {
        guard running, let sent else { return false }
        return acked.map { now - $0 < Self.workLimit } ?? (now - sent < 1_800_000)
    }

    static func feed(_ line: Substring, into rooms: inout [String: DotRoom]) {
        guard line.contains("orbit"), let at = CodexTurn.ms(String(line.prefix(24))) else { return }
        if line.contains("show notification"), let r = line.range(of: "notificationId=orbit-message-") {
            // orbit-message-["<account>","<user>","<room>","<message>"]
            guard let ids = try? JSONSerialization.jsonObject(with: Data(line[r.upperBound...].utf8)) as? [String], ids.count >= 3 else { return }
            rooms[ids[2], default: DotRoom()].arrived(at)
            return
        }
        guard line.contains("roomKind=dot"), let room = field("roomId", line), let stage = field("stage", line) else { return }
        let outcome = field("outcome", line), request = field("clientRequestId", line)
        switch (stage, outcome) {
        case ("client.send", "started"):
            var r = rooms[room] ?? DotRoom()
            r.running = true; r.sent = at; r.request = request; r.confirmed = false; r.unanswered = false; r.acked = nil
            rooms[room] = r
        case ("client.pubsub_received", "success"):      // your own message, echoed back by the server
            if rooms[room]?.request == request { rooms[room]?.confirmed = true }
        case ("client.pubsub_received", "unmatched"):    // a message that wasn't sent from here: it is Dot's
            var r = rooms[room] ?? DotRoom()
            r.arrived(at)
            rooms[room] = r
        case ("client.round_trip", "timeout"), ("client.send", "error"), ("client.http_send", "error"):
            if let r = rooms[room], r.running, r.acked == nil, r.request == request { rooms[room]?.running = false; rooms[room]?.unanswered = true }
        default: break
        }
    }

    private mutating func arrived(_ at: Double) {
        if running && !confirmed { return }                  // before yours is confirmed: still a reply to the previous one
        if let replied, abs(at - replied) < 2000 { return }  // the same message, in the notification and in the conversation
        unanswered = false
        replied = at
        if running, acked == nil, let sent, at - sent <= Self.ackWindow { acked = at } else { running = false }
    }

    private static func field(_ key: String, _ line: Substring) -> String? {
        guard let r = line.range(of: " \(key)=") else { return nil }
        let v = line[r.upperBound...].prefix { $0 != " " }
        return v == "undefined" ? nil : String(v)
    }
}

/// Reads only what was appended to a file since the last time, in whole lines.
struct LineTail {
    let path: String
    private var offset: UInt64 = 0
    private var opened = false

    init(path: String) { self.path = path }

    /// `limit`: on the first read, skips the beginning of files larger than this.
    mutating func next(limit: UInt64, _ line: (Data) -> Void) {
        guard let h = FileHandle(forReadingAtPath: path) else { return }
        defer { try? h.close() }
        guard let size = try? h.seekToEnd() else { return }
        if size < offset { offset = 0; opened = false }      // the file was replaced
        var partial = false
        if !opened { opened = true; if size > limit { offset = size - limit; partial = true } }
        guard size > offset, (try? h.seek(toOffset: offset)) != nil,
              let data = try? h.read(upToCount: Int(size - offset)), let last = data.lastIndex(of: 10) else { return }
        offset += UInt64(last - data.startIndex + 1)
        var lines = data[...last].split(separator: 10)
        if partial, !lines.isEmpty { lines.removeFirst() }   // started in the middle of a line
        for l in lines { line(Data(l)) }
    }
}

/// Reads the three sources. Runs off the main thread.
actor OpenAIReader {
    private let home: URL
    private let logs: URL
    private var rollouts: [String: (tail: LineTail, turn: CodexTurn)] = [:]
    private var logTails: [String: LineTail] = [:]
    private var rooms: [String: DotRoom] = [:]
    private var answering: [String: Double] = [:]   // ChatGPT conversation -> when it started replying
    private var answered: [String: Double] = [:]    // ChatGPT conversation -> when it finished, as seen by this app
    private var remote: [String: Double] = [:]      // replying outside the app -> when the server last confirmed it (also in `answering`)
    private var settled: [String: Double] = [:]     // not replying, according to the server -> the conversation's update time back then
    private var threadRows: [[String: Any]] = []    // last good read: a momentarily busy database doesn't clear the list
    private var chatRows: [[String: Any]] = []

    init(home: URL? = nil, logs: URL? = nil) {
        let user = FileManager.default.homeDirectoryForCurrentUser
        let env = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        self.home = home ?? env ?? user.appendingPathComponent(".codex")
        self.logs = logs ?? user.appendingPathComponent("Library/Logs/com.openai.codex")
    }

    private static let hour = 3_600_000.0

    /// `appRunning`: with ChatGPT.app closed, "replying" in the database is left over from a previous run.
    /// `streaming`: new answers from the server about the conversations in `unknownChats` (is it replying?).
    func read(appRunning: Bool, dotStatus: DotStatus? = nil, streaming: [String: Bool] = [:], now: Double = Date().timeIntervalSince1970 * 1000) -> [Session] {
        codex(now) + chatgpt(now, appRunning: appRunning, streaming: streaming) + dot(now, appRunning: appRunning, status: dotStatus.flatMap { $0.valid(at: now) ? $0 : nil })
    }

    // MARK: Codex

    private func stateDB() -> String? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
        let newest = names.compactMap { n -> Int? in
            guard n.hasPrefix("state_"), n.hasSuffix(".sqlite") else { return nil }
            return Int(n.dropFirst(6).dropLast(7))
        }.max()
        return newest.map { home.appendingPathComponent("state_\($0).sqlite").path }
    }

    private func codex(_ now: Double) -> [Session] {
        guard let db = stateDB() else { return [] }
        let since = Int((now - 24 * Self.hour) / 1000)
        if let r = SQLite.rows(db, "SELECT * FROM threads WHERE archived = 0 AND updated_at > \(since) ORDER BY updated_at DESC LIMIT 40") { threadRows = r }
        var used = Set<String>(), out: [Session] = []
        for r in threadRows {
            guard let id = r["id"] as? String, let path = r["rollout_path"] as? String, path.hasSuffix(".jsonl"),
                  r["thread_source"] as? String != "subagent",
                  (r["source"] as? String)?.contains("subagent") != true,      // subagent: the parent session is the one shown
                  let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
            else { continue }
            used.insert(path)
            var entry = rollouts[path] ?? (LineTail(path: path), CodexTurn())
            entry.tail.next(limit: 8_000_000) { entry.turn.feed($0) }
            rollouts[path] = entry
            let t = entry.turn
            let touched = modified.timeIntervalSince1970 * 1000
            // No activity for 30 min: the process died without closing the turn.
            let running = t.running && now - touched < 0.5 * Self.hour
            guard running || t.started != nil || t.ended != nil else { continue }
            let cwd = r["cwd"] as? String
            let title = [r["name"], r["title"]].compactMap { ($0 as? String)?.oneLine }.first { !$0.isEmpty }
            let created = ((r["created_at"] as? NSNumber)?.doubleValue ?? 0) * 1000
            out.append(Session(
                id: "codex:" + id,
                source: r["originator"] as? String == "codex_work_desktop" ? "chatgpt" : "codex",   // ChatGPT's Work mode
                host: nil, cwd: cwd, project: cwd.map { ($0 as NSString).lastPathComponent }, label: title,
                transcriptPath: path, status: running ? "running" : t.failed ? "error" : "idle",
                lastPrompt: running ? "Working…" : nil, lastMessage: t.message?.oneLine,
                lastTool: running ? ToolInfo(name: t.tool == nil ? nil : "Using", summary: t.tool) : nil, pending: nil,
                startedAt: created, updatedAt: touched, turnStartedAt: t.started ?? t.ended ?? created,
                idleSince: running ? nil : t.ended ?? touched))
        }
        rollouts = rollouts.filter { used.contains($0.key) }
        return out
    }

    // MARK: ChatGPT

    private static func updated(_ row: [String: Any]) -> Double { ((row["source_updated_at"] as? NSNumber)?.doubleValue ?? 0) * 1000 }

    /// Conversations only the server knows about: the ones replying outside the app and the recent ones that changed since the last answer.
    func unknownChats(now: Double = Date().timeIntervalSince1970 * 1000) -> [String] {
        let recent = chatRows.filter { r in
            guard let id = r["thread_id"] as? String, answering[id] == nil else { return false }
            let updated = Self.updated(r)
            return now - updated < 3 * Self.hour && settled[id] != updated
        }
        return remote.keys.sorted() + recent.prefix(5).compactMap { $0["thread_id"] as? String }
    }

    private func applyStreaming(_ streaming: [String: Bool], _ now: Double) {
        for (id, on) in streaming {
            let updated = chatRows.first { $0["thread_id"] as? String == id }.map(Self.updated)
            if on {
                if answering[id] == nil { answering[id] = updated ?? now; answered[id] = nil }
                remote[id] = now
            } else {
                if remote.removeValue(forKey: id) != nil { answering[id] = nil; answered[id] = now }
                // Just changed: the reply may not have started yet, so ask again.
                if let updated, now - updated > 60_000 { settled[id] = updated }
            }
        }
        // The server stopped answering: no way to tell whether the reply is ready.
        for (id, at) in remote where now - at > 60_000 { remote[id] = nil; answering[id] = nil }
        settled = settled.filter { now - $0.value < 3 * Self.hour }
    }

    private func chatgpt(_ now: Double, appRunning: Bool, streaming: [String: Bool]) -> [Session] {
        applyStreaming(streaming, now)
        let db = home.appendingPathComponent("sqlite/codex.db").path
        if !appRunning {
            answering = answering.filter { remote[$0.key] != nil }   // closed halfway: no way to say the reply is ready
        } else if let rows = SQLite.rows(db, "SELECT thread_id, observed_at_ms FROM active_chat_turns") {
            var active: [String: Double] = [:]
            for r in rows {
                guard let id = r["thread_id"] as? String, let at = (r["observed_at_ms"] as? NSNumber)?.doubleValue,
                      now - at < 2 * Self.hour else { continue }
                active[id] = at
            }
            for (id, at) in active where answering[id] == nil { answering[id] = at; answered[id] = nil }
            for id in Array(answering.keys) where active[id] == nil && remote[id] == nil { answering[id] = nil; answered[id] = now }
        }
        answered = answered.filter { now - $0.value < 24 * Self.hour }

        if let r = SQLite.rows(db, """
            SELECT c.* FROM local_thread_catalog c JOIN local_thread_catalog_hosts h ON h.host_id = c.host_id
            WHERE h.host_kind = 'chatgpt' AND c.missing_candidate = 0 ORDER BY c.source_updated_at DESC LIMIT 40
            """) { chatRows = r }
        var out: [Session] = [], listed = Set<String>()
        for r in chatRows {
            guard let id = r["thread_id"] as? String, listed.insert(id).inserted else { continue }
            let updated = Self.updated(r)
            let unread = (r["chatgpt_async_status"] as? NSNumber)?.intValue == 4   // long task with an unread reply
            out.append(contentsOf: chat(id, (r["display_title"] as? String)?.oneLine, r["host_id"] as? String, updated, unread, now))
        }
        // Brand-new conversation: already replying but not in the catalog yet.
        for (id, at) in answering where !listed.contains(id) { out += chat(id, nil, nil, at, false, now) }
        return out
    }

    private func chat(_ id: String, _ title: String?, _ host: String?, _ updated: Double, _ unread: Bool, _ now: Double) -> [Session] {
        let start = answering[id], end = answered[id]
        guard start != nil || end != nil || now - updated < 3 * Self.hour || (unread && now - updated < 24 * Self.hour) else { return [] }
        let ready = end != nil || unread
        return [Session(id: "chatgpt:" + id, source: "chatgpt", host: host, cwd: nil, project: nil,
                        label: title.flatMap { $0.isEmpty ? nil : $0 } ?? "New conversation", transcriptPath: nil,
                        status: start != nil ? "running" : ready ? "idle" : "done",
                        lastPrompt: start != nil ? "Replying…" : nil,
                        lastMessage: start != nil ? nil : ready ? "Reply ready" : "Recent conversation",
                        lastTool: nil, pending: nil, startedAt: updated, updatedAt: max(updated, start ?? 0, end ?? 0),
                        turnStartedAt: start ?? updated, idleSince: start != nil ? nil : end ?? updated)]
    }

    // MARK: Dot

    private func dot(_ now: Double, appRunning: Bool, status: DotStatus?) -> [Session] {
        // One folder per day (UTC). The main process's file has "-t0-" in its name.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        var files: [String] = []
        for back in [86_400.0, 0] {
            let d = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: now / 1000 - back))
            let dir = logs.appendingPathComponent(String(format: "%04d/%02d/%02d", d.year!, d.month!, d.day!))
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.contains("-t0-") && $0.hasSuffix(".log") }
            let dated = names.map { n -> (String, Date) in
                let p = dir.appendingPathComponent(n).path
                return (p, ((try? FileManager.default.attributesOfItem(atPath: p)[.modificationDate]) as? Date) ?? .distantPast)
            }
            files += dated.sorted { $0.1 < $1.1 }.map(\.0)
        }
        for f in files {
            var tail = logTails[f] ?? LineTail(path: f)
            tail.next(limit: 16_000_000) { DotRoom.feed(Substring(decoding: $0, as: UTF8.self), into: &rooms) }
            logTails[f] = tail
        }
        logTails = logTails.filter { files.contains($0.key) }

        var all = rooms
        if let s = status, s.working, all[s.room] == nil { all[s.room] = DotRoom() }   // requested from outside this Mac
        return all.compactMap { id, r in
            let real = status.flatMap { $0.room == id ? $0 : nil }
            let waiting = r.running && r.acked == nil      // you sent a message and it hasn't said anything yet
            if let real, real.working {
                // The turn starts at your message, if that is what caused it; otherwise, when Dot started working.
                let start = r.sent.flatMap { real.since - $0 < DotRoom.workLimit ? $0 : nil } ?? real.since
                return Session(id: "dot:" + id, source: "dot", host: nil, cwd: nil, project: nil, label: "Dot", transcriptPath: nil,
                               status: real.needsInput ? "waiting" : "running", lastPrompt: real.text, lastMessage: real.needsInput ? real.text : nil,
                               lastTool: nil, pending: nil, startedAt: start, updatedAt: max(r.sent ?? 0, r.replied ?? 0, start),
                               turnStartedAt: start, idleSince: nil)
            }
            let last = max(r.sent ?? 0, r.replied ?? 0)
            guard now - last < 24 * Self.hour else { return nil }
            // With the real status at "active", only the moment between your message and Dot starting counts.
            let running = real != nil ? waiting && now - (r.sent ?? 0) < 60_000 : appRunning && r.working(at: now)
            return Session(id: "dot:" + id, source: "dot", host: nil, cwd: nil, project: nil, label: "Dot", transcriptPath: nil,
                           status: running ? "running" : "idle",
                           lastPrompt: running ? (waiting ? "Replying…" : "Replied; probably still working…") : nil,
                           lastMessage: running ? nil : r.unanswered || waiting ? Session.unanswered : "Sent a message",
                           lastTool: nil, pending: nil, startedAt: r.sent ?? last, updatedAt: last,
                           turnStartedAt: r.sent ?? last, idleSince: running ? nil : last)
        }
    }
}

extension String {
    /// The first part of a text, on a single line, to fit in the panel.
    var oneLine: String { prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " ") }
}

/// Read-only query. `nil`: the database is missing, busy or in another format (not the same as "no rows").
enum SQLite {
    static func rows(_ path: String, _ sql: String) -> [[String: Any]]? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        var db: OpaquePointer?, st: OpaquePointer?
        defer { sqlite3_finalize(st); sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 200)
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return nil }
        var out: [[String: Any]] = []
        while true {
            let step = sqlite3_step(st)
            if step == SQLITE_DONE { return out }
            guard step == SQLITE_ROW else { return nil }
            var row: [String: Any] = [:]
            for i in 0..<sqlite3_column_count(st) {
                let name = String(cString: sqlite3_column_name(st, i))
                switch sqlite3_column_type(st, i) {
                case SQLITE_INTEGER: row[name] = NSNumber(value: sqlite3_column_int64(st, i))
                case SQLITE_FLOAT: row[name] = NSNumber(value: sqlite3_column_double(st, i))
                case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(st, i))
                default: break
                }
            }
            out.append(row)
        }
    }
}
