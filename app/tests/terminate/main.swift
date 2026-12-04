// Ending sessions, with fake processes and a temporary HOME.
import Foundation

let home = FileManager.default.temporaryDirectory.appendingPathComponent("terminate-\(UUID().uuidString)")
let records = home.appendingPathComponent(".claude/sessions")
try FileManager.default.createDirectory(at: records, withIntermediateDirectories: true)
setenv("HOME", home.path, 1)

func launch(_ name: String, _ body: String) throws -> (Process, String) {
    let file = home.appendingPathComponent(name)
    try body.write(to: file, atomically: true, encoding: .utf8)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/bash")
    p.arguments = [file.path]
    try p.run()
    let id = UUID().uuidString.lowercased()
    try #"{"pid":\#(p.processIdentifier),"sessionId":"\#(id)"}"#
        .write(to: records.appendingPathComponent("\(p.processIdentifier).json"), atomically: true, encoding: .utf8)
    Thread.sleep(forTimeInterval: 0.5)
    return (p, id)
}

let (normal, normalId) = try launch("claude-normal", "while :; do sleep 0.2; done")
let (neighbor, neighborId) = try launch("claude-neighbor", "while :; do sleep 0.2; done")
let (stuck, stuckId) = try launch("claude-stuck", "trap '' TERM\nsleep 987 &\necho $! > '\(home.path)/child'\nwhile :; do sleep 0.2; done")
let (other, otherId) = try launch("other-program", "while :; do sleep 0.2; done")

let r1 = await SessionTerminator.local(id: normalId)
check(r1 == .ended && !normal.isRunning, "ends the session's process")
check(neighbor.isRunning, "leaves other sessions alone")
let child = Int32(try String(contentsOf: home.appendingPathComponent("child"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))!
let r2 = await SessionTerminator.local(id: stuckId)
check(r2 == .ended && !stuck.isRunning, "force-ends a process that ignores SIGTERM")
Thread.sleep(forTimeInterval: 0.3)
check(kill(child, 0) != 0, "takes down the command the stuck session was running")
let r3 = await SessionTerminator.local(id: normalId)
check(r3 == .notFound, "record without a live process: not found")
let r4 = await SessionTerminator.local(id: otherId)
check(r4 == .notFound && other.isRunning, "pid reused by another program: doesn't kill it")
let r5 = await SessionTerminator.local(id: "x'; import os")
check(r5 == .unreachable, "an id in the wrong format is refused")
let r6 = await SessionTerminator.remote(id: neighborId, host: "no-such-host.invalid", command: "python -")
check(r6 == .unreachable && neighbor.isRunning, "unreachable machine: unreachable, not notFound")

neighbor.terminate(); other.terminate()
try? FileManager.default.removeItem(at: home)
finish()
