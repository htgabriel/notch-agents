import AppKit
import Foundation

/// Finds where a Claude Code session's conversation lives on this Mac:
/// in the Claude app (Code tab) or in a terminal.
enum LocalSession {
    private static let home = FileManager.default.homeDirectoryForCurrentUser

    // MARK: Claude app

    struct Desktop { let localId: String; let title: String? }
    private struct Entry { let cliId: String; let desktop: Desktop?; let focused: Double? }

    // There are hundreds of files and tens of MB: only what changed since the last query is read again.
    private static let lock = NSLock()
    private static var cache: [String: (modified: Date, size: Int, entry: Entry?)] = [:]

    /// The Claude app stores each session in claude-code-sessions/**/local_<id>.json, along with the CLI session id.
    private static func entries() -> [Entry] {
        lock.lock(); defer { lock.unlock() }
        let root = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return [] }
        var next: [String: (modified: Date, size: Int, entry: Entry?)] = [:]
        for case let url as URL in files where url.lastPathComponent.hasPrefix("local_") && url.pathExtension == "json" {
            guard let v = try? url.resourceValues(forKeys: keys), let modified = v.contentModificationDate, let size = v.fileSize else { continue }
            if let c = cache[url.path], c.modified == modified, c.size == size { next[url.path] = c; continue }
            next[url.path] = (modified, size, autoreleasepool { parse(url) })
        }
        cache = next
        return next.values.compactMap(\.entry)
    }

    private static func parse(_ url: URL) -> Entry? {
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cli = obj["cliSessionId"] as? String else { return nil }
        var desktop: Desktop?
        if let id = obj["sessionId"] as? String, id.range(of: "^local_[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil {
            desktop = Desktop(localId: id, title: obj["title"] as? String)
        }
        return Entry(cliId: cli, desktop: desktop, focused: (obj["lastFocusedAt"] as? NSNumber)?.doubleValue)
    }

    static func warm() { _ = entries() }

    static func desktop(cliId: String) -> Desktop? {
        entries().first { $0.cliId == cliId && $0.desktop != nil }?.desktop
    }

    /// When each Code tab session was last focused in the Claude app (CLI id -> ms).
    static func desktopFocus() -> [String: Double] {
        var out: [String: Double] = [:]
        for e in entries() { if let f = e.focused { out[e.cliId] = max(out[e.cliId] ?? 0, f) } }
        return out
    }

    /// Deep link to a Code tab session in the Claude app.
    static func openInDesktop(_ d: Desktop) -> Bool {
        guard let url = URL(string: "claude://code/continue?session=\(d.localId)") else { return false }
        return NSWorkspace.shared.open(url)
    }

    // MARK: Terminal

    struct Process { let pid: Int32; let name: String? }

    /// Claude Code registers every live process in ~/.claude/sessions/<pid>.json.
    static func process(cliId: String) -> Process? {
        let dir = home.appendingPathComponent(".claude/sessions")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return nil }
        for n in names where n.hasSuffix(".json") {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent(n)),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  obj["sessionId"] as? String == cliId,
                  let pid = (obj["pid"] as? NSNumber)?.int32Value, kill(pid, 0) == 0
            else { continue }
            return Process(pid: pid, name: obj["name"] as? String)
        }
        return nil
    }

    /// Brings forward the terminal (the right tab, when possible) the process is running in.
    static func focusTerminal(of pid: Int32) -> Bool {
        let tty = run("/bin/ps", ["-o", "tty=", "-p", "\(pid)"]).trimmingCharacters(in: .whitespacesAndNewlines)
        // Walks up the process tree to the application hosting the terminal.
        var current = pid
        var host: NSRunningApplication?
        for _ in 0..<12 {
            let parent = Int32(run("/bin/ps", ["-o", "ppid=", "-p", "\(current)"]).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
            guard parent > 1 else { break }
            if let app = NSRunningApplication(processIdentifier: parent), app.activationPolicy == .regular { host = app; break }
            current = parent
        }
        guard let host else { return false }
        let dev = "/dev/\(tty)"
        if tty.hasPrefix("ttys") {
            switch host.bundleIdentifier {
            case "com.apple.Terminal":
                osascript("""
                tell application "Terminal"
                    repeat with w in windows
                        repeat with t in tabs of w
                            if tty of t is "\(dev)" then
                                set selected of t to true
                                set index of w to 1
                            end if
                        end repeat
                    end repeat
                end tell
                """)
            case "com.googlecode.iterm2":
                osascript("""
                tell application "iTerm2"
                    repeat with w in windows
                        repeat with t in tabs of w
                            repeat with s in sessions of t
                                if tty of s is "\(dev)" then
                                    select w
                                    select t
                                    select s
                                end if
                            end repeat
                        end repeat
                    end repeat
                end tell
                """)
            default: break   // VS Code and others: all we can do is bring the application forward
            }
        }
        return host.activate()
    }

    private static func osascript(_ source: String) { _ = run("/usr/bin/osascript", ["-e", source]) }

    private static func run(_ tool: String, _ args: [String]) -> String {
        let p = Foundation.Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return "" }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(data: data, encoding: .utf8) ?? ""
    }
}
