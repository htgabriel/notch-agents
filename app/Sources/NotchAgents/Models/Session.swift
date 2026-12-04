import Foundation

struct Pending: Decodable, Equatable {
    let id: String
    let kind: String      // "permission" | "guard"
    let tool: String?
    let summary: String?
    let questions: [Question]?   // question with options (AskUserQuestion)
}

struct Question: Decodable, Equatable {
    struct Option: Decodable, Equatable { let label: String; let description: String? }
    let question: String
    let header: String?
    let multiSelect: Bool?
    let options: [Option]
}

struct ToolInfo: Decodable, Equatable {
    let name: String?
    let summary: String?
}

struct Session: Decodable, Identifiable, Equatable {
    let id: String
    let source: String    // "mac" (this Mac) | "vps" (the collector's machine) | another machine's name | "chat" (claude.ai) | "codex" | "chatgpt" | "dot"
    let host: String?
    let cwd: String?
    let project: String?
    let label: String?        // title given by the collector (e.g. a CodeDen conversation)
    var app: String? = nil    // program that manages the session, when an integration says so (e.g. "CodeDen")
    let transcriptPath: String?
    var status: String    // running | waiting | idle | done | error
    let lastPrompt: String?
    let lastMessage: String?
    let lastTool: ToolInfo?
    let pending: Pending?
    let startedAt: Double
    let updatedAt: Double
    let turnStartedAt: Double?   // start of the current turn (when it began working)
    let idleSince: Double?       // when it stopped

    var title: String { label ?? project ?? String(id.prefix(8)) }
    /// The row's badge: the machine and, when known, the program: "PC · CodeDen".
    var badge: String { source.uppercased() + (app.map { " · \($0)" } ?? "") }
    var isActive: Bool { status == "running" || status == "waiting" }
    var turnStart: Date { Date(timeIntervalSince1970: (turnStartedAt ?? startedAt) / 1000) }
    var stopped: Date { Date(timeIntervalSince1970: (idleSince ?? updatedAt) / 1000) }
    /// Elapsed time in its largest sensible unit: "42s", "12m", "3h", "2d".
    /// Seconds only appear in the first minute of a turn; past one hour, minutes only while they help.
    static func friendly(_ seconds: Double, seconds showSeconds: Bool) -> String {
        let s = max(0, Int(seconds))
        if s < 60 { return showSeconds ? "\(s)s" : "just now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86_400 {
            let h = s / 3600, m = (s % 3600) / 60
            return h < 3 && m > 0 && showSeconds ? "\(h)h \(m)m" : "\(h)h"
        }
        return "\(s / 86_400)d"
    }

    /// The row's time text: how long the turn has been running, or how long ago it stopped.
    func timeLabel(at now: Date) -> String {
        if isActive { return Session.friendly(now.timeIntervalSince(turnStart), seconds: true) }
        let ago = Session.friendly(now.timeIntervalSince(stopped), seconds: false)
        return ago == "just now" ? "\(stoppedVerb) just now" : "\(stoppedVerb) \(ago) ago"
    }

    static let unanswered = "No reply yet"
    var stoppedVerb: String {
        switch status {
        case "done": return "finished"
        case "error": return "failed"
        case "idle" where (provider == .chatgpt || provider == .dot) && lastMessage != Session.unanswered: return "replied"
        default: return "stopped"
        }
    }

    var subtitle: String {
        if let p = pending, p.questions != nil { return p.summary ?? "Question for you" }
        if let p = pending { return "\(p.tool ?? "Tool"): \(p.summary ?? "")" }
        switch status {
        case "running":
            if let t = lastTool, let n = t.name { return "\(n): \(t.summary ?? "")" }
            return lastPrompt ?? "Working…"
        case "waiting": return lastMessage ?? "Waiting for you"
        default: return lastMessage ?? lastPrompt ?? ""
        }
    }
}

struct Snapshot: Decodable { let sessions: [Session] }

extension Session {
    /// A claude.ai conversation as a row in the panel.
    static func chat(_ c: ChatMonitor.Chat, unread: Bool) -> Session {
        let status = c.generating ? "running" : unread ? "idle" : "done"
        return Session(id: "chat:" + c.uuid, source: "chat", host: nil, cwd: nil, project: nil, label: c.name,
                       transcriptPath: nil, status: status,
                       lastPrompt: c.generating ? "Replying…" : nil,
                       lastMessage: c.generating ? nil : unread ? "Reply ready" : "Seen",
                       lastTool: nil, pending: nil, startedAt: c.updated, updatedAt: c.updated,
                       turnStartedAt: c.updated, idleSince: c.settled > 0 ? c.settled : c.updated)
    }
    /// Goes to "Earlier": finished, or stopped since before `cutoff` (ms). A pending request never does.
    func isPrevious(cutoff: Double) -> Bool {
        guard pending == nil, !isActive else { return false }
        return status == "done" || (idleSince ?? updatedAt) < cutoff
    }
    /// List order: most recent turn first. Doesn't use `updatedAt`, which changes on every command and made rows swap
    /// places all the time. Only a session that starts a new turn or waits for your decision moves up (pending comes first).
    static func before(_ a: Session, _ b: Session) -> Bool {
        if (a.pending != nil) != (b.pending != nil) { return a.pending != nil }
        return (a.turnStart, a.id) > (b.turnStart, b.id)   // the id breaks ties, so the order never flickers
    }
    /// Whose session it is: decides the row's icon.
    enum Provider { case claude, codex, chatgpt, dot }
    var provider: Provider {
        switch source {
        case "codex": return .codex
        case "chatgpt": return .chatgpt
        case "dot": return .dot
        default: return .claude
        }
    }
    /// Link that opens the conversation: in ChatGPT.app (Codex and Dot) or the browser (ChatGPT). The row id is "<kind>:<id>".
    var openAILink: URL? {
        guard provider != .claude else { return nil }
        if source == "dot" { return URL(string: "codex://dots") }
        let raw = String(id.drop { $0 != ":" }.dropFirst())
        guard raw.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil else { return nil }
        // Cloud conversation: ChatGPT.app has no deep link to it (codex://threads only opens sessions on this Mac).
        return URL(string: (id.hasPrefix("chatgpt:") ? "https://chatgpt.com/c/" : "codex://threads/") + raw)
    }
    /// Only Claude Code sessions go through the collector: the others can't be replied to or ended from here.
    var controllable: Bool { provider == .claude && source != "chat" }
    /// A session on a Windows machine: its folder path starts with a drive letter.
    var onWindows: Bool { (cwd ?? transcriptPath ?? "").range(of: #"^([A-Za-z]:|\\\\)"#, options: .regularExpression) != nil }
    var chatUUID: String? { source == "chat" ? String(id.dropFirst(5)) : nil }
}
