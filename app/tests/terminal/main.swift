// The scripts that open sessions in a terminal. Run for real, with fake `ssh` and `claude` that print what they received.
import Foundation

let dir = FileManager.default.temporaryDirectory.appendingPathComponent("terminal-\(UUID().uuidString)")
let project = dir.appendingPathComponent("it's $(touch pwned) a folder")
try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
func tool(_ name: String, _ body: String) throws {
    let f = dir.appendingPathComponent(name)
    try "#!/bin/sh\n\(body)\n".write(to: f, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
}
try tool("claude", #"printf 'claude %s|%s|%s' "$1" "$2" "$PWD""#)
try tool("ssh", #"printf 'ssh %s>' "$2"; [ "$2" = win ] && printf '%s' "$3" || exec /bin/sh -c "$3""#)

func session(_ source: String, cwd: String?, transcript: String? = nil) throws -> Session {
    var o: [String: Any] = ["id": "abc", "source": source, "status": "idle", "startedAt": 0, "updatedAt": 0]
    o["cwd"] = cwd; o["transcriptPath"] = transcript
    return try JSONDecoder().decode(Session.self, from: JSONSerialization.data(withJSONObject: o))
}
func run(_ script: String) throws -> String {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = ["-fc", script]
    p.currentDirectoryURL = dir
    // SHELL: a login shell would rebuild PATH and lose the fake tools
    try tool("sh-login", #"shift; exec /bin/sh -c "$@""#)
    p.environment = ["PATH": dir.path + ":/usr/bin:/bin", "SHELL": dir.appendingPathComponent("sh-login").path, "HOME": dir.path]
    p.standardOutput = out
    try p.run(); p.waitUntilExit()
    return String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
}
var config = Config()
config.sshHosts = ["linux": "lin", "pc": "win"]

let local = try run(TerminalScript.open(session("mac", cwd: project.path), config).get())
check(local.hasPrefix("claude --resume|abc|") && local.hasSuffix("it's $(touch pwned) a folder"), "this Mac: resumes in the session's folder")
let linux = try run(TerminalScript.open(session("linux", cwd: project.path), config).get())
check(linux.hasPrefix("ssh lin>claude --resume|abc|") && linux.hasSuffix("it's $(touch pwned) a folder"), "another machine: the folder survives ssh's second shell")
let windows = try run(TerminalScript.open(session("pc", cwd: #"C:\it's here"#), config).get())
check(windows == #"ssh win>Set-Location -LiteralPath 'C:\it''s here'; claude --resume 'abc'"#, "Windows: PowerShell quoting")
check(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("pwned").path), "a folder name is never run as a command")

func problem(_ r: Result<String, TerminalScript.Problem>) -> String? { if case .failure(let p) = r { return p.message }; return nil }
check(try problem(TerminalScript.open(session("other", cwd: "/x"), config)) == "No ssh host configured for other", "machine without an ssh host: says so")
check(try problem(TerminalScript.open(session("vps", cwd: "/x"), config)) == "No transcript to follow yet", "collector's machine without a transcript: says so")

let mine = dir.appendingPathComponent("mine.jsonl")
try "".write(to: mine, atomically: true, encoding: .utf8)
try tool("python3", "printf 'python %s' \"$1\"")
check(try run(TerminalScript.pythonAsOwner(of: mine.path)) == "python -", "ending a session of your own user: no sudo")

try? FileManager.default.removeItem(at: dir)
finish()
