import Foundation

/// Actually ends the Claude Code process behind a session, on this Mac or on another machine over ssh.
/// Claude Code registers each process in `~/.claude/sessions/<pid>.json`, along with the session id.
enum SessionTerminator {
    enum Outcome: String {
        case ended         // there was a process and it is gone
        case notFound      // no live process with that id
        case survived      // it resisted
        case unreachable   // the machine couldn't be queried: nothing is known about the process
    }

    /// The same script works on macOS, Linux and Windows; it goes through Python's stdin. `__ID__` is replaced by the id.
    private static let script = #"""
import glob, json, os, signal, subprocess, time
ID = '__ID__'
WIN = os.name == 'nt'

def out(*cmd):
    return subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.decode('utf-8', 'replace').strip()

def alive(pid):
    # check the name: the record may be left over from an old process, and the pid may now belong to another program
    if WIN:
        return out('tasklist', '/FI', 'PID eq %d' % pid, '/FO', 'CSV', '/NH').lower().startswith('"claude')
    line = out('ps', '-o', 'stat=,command=', '-p', str(pid))
    return bool(line) and not line.startswith('Z') and 'claude' in line.lower()

def descendants(pid):
    pairs = [l.split() for l in out('ps', '-axo', 'pid=,ppid=').splitlines()]
    found, queue = [], [pid]
    while queue:
        p = queue.pop()
        new = [int(a) for a, b in pairs if int(b) == p]
        found += new
        queue += new
    return found

def send(pid, s):
    try: os.kill(pid, s)
    except OSError: pass

def wait(pid, seconds):
    end = time.time() + seconds
    while time.time() < end:
        if not alive(pid): return True
        time.sleep(0.2)
    return not alive(pid)

pids = []
for f in glob.glob(os.path.join(os.path.expanduser('~'), '.claude', 'sessions', '*.json')):
    try:
        with open(f, encoding='utf-8') as h: o = json.load(h)
        if o.get('sessionId') == ID and int(o['pid']) > 1 and alive(int(o['pid'])): pids.append(int(o['pid']))
    except Exception:
        pass

ok = True
for pid in pids:
    if WIN:
        out('taskkill', '/PID', str(pid), '/T', '/F')
    else:
        tree = descendants(pid)
        send(pid, signal.SIGTERM)          # a chance to save the conversation
        if not wait(pid, 5):
            for p in [pid] + tree: send(p, signal.SIGKILL)
    ok = wait(pid, 5) and ok
print('outcome=' + ('notFound' if not pids else 'ended' if ok else 'survived'))
"""#

    static func local(id: String) async -> Outcome {
        await run("/usr/bin/python3", ["-"], id: id)
    }

    /// `command`: how to call the other machine's Python reading from stdin. Uses your regular ssh key.
    /// `BatchMode`: never tries a password.
    static func remote(id: String, host: String, command: String) async -> Outcome {
        await run("/usr/bin/ssh", ["-o", "BatchMode=yes", "-o", "ConnectTimeout=8", "-o", "LogLevel=ERROR", host, command], id: id)
    }

    private static func run(_ tool: String, _ args: [String], id: String) async -> Outcome {
        // The id goes into the script's text: only the session id format is accepted.
        guard UUID(uuidString: id) != nil else { return .unreachable }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = args
                let input = Pipe(), output = Pipe()
                p.standardInput = input
                p.standardOutput = output
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: .unreachable); return }
                // ssh dying before it reads stdin: without this, the write kills the app with SIGPIPE
                _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
                try? input.fileHandleForWriting.write(contentsOf: Data(script.replacingOccurrences(of: "__ID__", with: id).utf8))
                try? input.fileHandleForWriting.close()
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit()
                let prefix = "outcome="
                let line = text.split(whereSeparator: \.isNewline).last { $0.hasPrefix(prefix) }
                cont.resume(returning: line.flatMap { Outcome(rawValue: String($0.dropFirst(prefix.count))) } ?? .unreachable)
            }
        }
    }
}
