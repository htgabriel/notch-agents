import Foundation

/// The shell commands behind "Open" and "End session": what runs in the terminal here and, over ssh, on other machines.
enum TerminalScript {
    struct Problem: Error { let message: String }

    /// Quotes for sh and zsh.
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    private static func powerShellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "''") + "'" }

    /// A zsh script that opens the session. Collector's machine: follows the turn live, read-only. Others: resumes the session.
    static func open(_ s: Session, _ config: Config) -> Result<String, Problem> {
        if s.source == "mac" {
            return .success("#!/bin/zsh\ncd \(quote(s.cwd ?? NSHomeDirectory())) && claude --resume \(quote(s.id))\n")
        }
        if s.source == "vps" {
            guard let path = s.transcriptPath else { return .failure(Problem(message: "No transcript to follow yet")) }
            return .success(follow(path, title: s.title, host: config.sshHost ?? s.host ?? "vps"))
        }
        guard let host = config.sshHosts[s.source] else { return .failure(Problem(message: "No ssh host configured for \(s.source)")) }
        // On Windows, the remote shell must be PowerShell.
        let remote = s.onWindows
            ? "Set-Location -LiteralPath \(powerShellQuote(s.cwd ?? "~")); claude --resume \(powerShellQuote(s.id))"
            : "exec \"${SHELL:-/bin/sh}\" -lc " + quote("cd \(quote(s.cwd ?? ".")) && claude --resume \(quote(s.id))")
        return .success("#!/bin/zsh\nexec ssh -t \(quote(host)) \(quote(remote))\n")
    }

    /// Only follows the turn's transcript, without touching it. If it belongs to another user, reads it through passwordless sudo.
    private static func follow(_ path: String, title: String, host: String) -> String {
        let tz = quote(TimeZone.current.identifier)
        // login shell: node from nvm and the like is only in PATH this way
        let inner = "p=\(quote(path)); w=\"$HOME/.local/share/notch-agents/collector/watch.js\"; [ -f \"$w\" ] || w=/opt/notch-agents/collector/watch.js; "
            + "if [ -r \"$p\" ]; then TZ=\(tz) exec node \"$w\" \"$p\"; else exec sudo -n -u \"$(sudo -n stat -c %U \"$p\")\" env TZ=\(tz) node \"$w\" \"$p\"; fi"
        let remote = "exec \"${SHELL:-/bin/sh}\" -lc \(quote(inner))"
        let title = title.filter { $0.isLetter || $0.isNumber || "-_. ".contains($0) }
        return "#!/bin/zsh\nprintf '\\e]0;\(title) — following\\a'\nexec ssh -t \(quote(host)) \(quote(remote))\n"
    }

    /// Python reading a script from stdin as the transcript's owner: the agent may run as another user, which takes passwordless sudo.
    static func pythonAsOwner(of transcript: String) -> String {
        let p = quote(transcript)
        return "if [ -O \(p) ]; then python3 -; else u=$(sudo -n stat -c %U \(p)) && sudo -n -H -u \"$u\" python3 -; fi"
    }
}
