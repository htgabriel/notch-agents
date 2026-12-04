// Reading Codex, ChatGPT and Dot, with fake files in a temporary folder.
// With the argument "real", just lists what exists on this Mac right now.
import Foundation
import SQLite3

if CommandLine.arguments.contains("real") {
    for s in await OpenAIReader().read(appRunning: true) {
        print(s.source, s.status, s.timeLabel(at: Date()), "|", s.title, "|", s.subtitle.prefix(60), "|", s.openAILink?.absoluteString ?? "-")
    }
    exit(0)
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("openai-test-\(UUID().uuidString)")
let home = root.appendingPathComponent("codex"), logs = root.appendingPathComponent("logs")
try FileManager.default.createDirectory(at: home.appendingPathComponent("sqlite"), withIntermediateDirectories: true)
let now = Date().timeIntervalSince1970 * 1000

let iso = ISO8601DateFormatter()
iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
func t(_ ago: Double) -> String { iso.string(from: Date(timeIntervalSince1970: now / 1000 - ago)) }

func sql(_ file: String, _ commands: String) {
    var db: OpaquePointer?
    sqlite3_open(home.appendingPathComponent(file).path, &db)
    if sqlite3_exec(db, commands, nil, nil, nil) != SQLITE_OK { print("SQL:", String(cString: sqlite3_errmsg(db))); check(false, "fixture SQL") }
    sqlite3_close(db)
}
func append(_ url: URL, _ text: String) {
    if let h = try? FileHandle(forWritingTo: url) { _ = try? h.seekToEnd(); h.write(Data(text.utf8)); try? h.close() }
    else { try! text.write(to: url, atomically: true, encoding: .utf8) }
}

// Codex
let rollout = home.appendingPathComponent("a.jsonl")
let sec = Int(now / 1000)
sql("state_5.sqlite", """
CREATE TABLE threads (id TEXT, rollout_path TEXT, created_at INTEGER, updated_at INTEGER, source TEXT, cwd TEXT, title TEXT, name TEXT, archived INTEGER, thread_source TEXT, originator TEXT);
INSERT INTO threads VALUES ('a','\(rollout.path)',\(sec),\(sec),'cli','/x/project','first message','My title',0,'user','Codex Desktop');
INSERT INTO threads VALUES ('b','\(rollout.path)',\(sec),\(sec),'cli','/x','archived',NULL,1,'user',NULL);
INSERT INTO threads VALUES ('c','\(rollout.path)',\(sec),\(sec),'{"subagent":{}}','/x','sub',NULL,0,'subagent',NULL);
INSERT INTO threads VALUES ('d','\(rollout.path)',\(sec),\(sec),'vscode','/x','work',NULL,0,'user','codex_work_desktop');
INSERT INTO threads VALUES ('e','/does/not/exist.jsonl',\(sec),\(sec),'vscode','/x','imported',NULL,0,NULL,NULL);
""")
append(rollout, """
{"timestamp":"\(t(60))","type":"event_msg","payload":{"type":"task_started","turn_id":"1"}}
{"timestamp":"\(t(50))","type":"response_item","payload":{"type":"function_call","name":"exec_command"}}

""")
// ChatGPT
sql("sqlite/codex.db", """
CREATE TABLE local_thread_catalog_hosts (host_id TEXT, host_kind TEXT);
INSERT INTO local_thread_catalog_hosts VALUES ('local','local'),('chatgpt:c:u','chatgpt');
CREATE TABLE local_thread_catalog (host_id TEXT, thread_id TEXT, display_title TEXT, source_updated_at REAL, missing_candidate INTEGER, chatgpt_async_status INTEGER);
INSERT INTO local_thread_catalog VALUES ('chatgpt:c:u','g1','Recent',\(now / 1000 - 600),0,NULL),('chatgpt:c:u','g2','Old',\(now / 1000 - 90000),0,NULL),('local','a','Local',\(now / 1000),0,NULL);
CREATE TABLE active_chat_turns (thread_id TEXT, observed_at_ms INTEGER);
INSERT INTO active_chat_turns VALUES ('g1',\(Int(now) - 5000)),('new',\(Int(now) - 2000));
""")
// Dot
let day = logs.appendingPathComponent(t(0).prefix(10).replacingOccurrences(of: "-", with: "/"))
try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
let log = day.appendingPathComponent("codex-desktop-x-1-t0-i1-000000-0.log")
func orbit(_ ago: Double, _ stage: String, _ outcome: String, _ req: String) -> String {
    "\(t(ago)) info [electron-message-handler] Orbit messaging stage clientRequestId=\(req) event=orbit.messaging.stage outcome=\(outcome) roomId=room roomKind=dot stage=\(stage) surface=orbit\n"
}
append(log, orbit(30, "client.send", "started", "r1") + orbit(29.5, "client.pubsub_received", "unmatched", "undefined") + orbit(29, "client.pubsub_received", "success", "r1"))

let reader = OpenAIReader(home: home, logs: logs)
func snapshot(app: Bool = true) async -> [String: Session] {
    Dictionary(uniqueKeysWithValues: await reader.read(appRunning: app).map { ($0.id, $0) })
}

var r = await snapshot()
check(Set(r.keys) == ["codex:a", "codex:d", "chatgpt:g1", "chatgpt:new", "dot:room"], "only the right rows: \(r.keys.sorted())")
check(r["codex:a"]?.status == "running" && r["codex:a"]?.subtitle == "Using: exec_command", "Codex working, with the tool")
check(r["codex:a"]?.title == "My title" && r["codex:a"]?.source == "codex", "Codex title")
check(r["codex:d"]?.source == "chatgpt", "Work mode shows up as ChatGPT")
check(r["codex:a"]?.openAILink?.absoluteString == "codex://threads/a", "Codex link")
check(r["chatgpt:g1"]?.status == "running" && r["chatgpt:new"]?.title == "New conversation", "ChatGPT replying, even outside the catalog")
check(r["chatgpt:g1"]?.openAILink?.absoluteString == "https://chatgpt.com/c/g1", "ChatGPT link")
check(r["dot:room"]?.status == "running", "Dot: a message arriving before the confirmation doesn't end the turn")

append(rollout, "{\"timestamp\":\"\(t(5))\",\"type\":\"event_msg\",\"payload\":{\"type\":\"task_comp")   // half a line
r = await snapshot()
check(r["codex:a"]?.status == "running", "an incomplete line waits")
append(rollout, "lete\",\"last_agent_message\":\"Done,\\nall finished\"}}\n")
sql("sqlite/codex.db", "DELETE FROM active_chat_turns")
append(log, orbit(25, "client.pubsub_received", "unmatched", "undefined"))
r = await snapshot()
check(r["codex:a"]?.status == "idle" && r["codex:a"]?.subtitle == "Done, all finished", "Codex finished, with its last message")
check(r["chatgpt:g1"]?.status == "idle" && r["chatgpt:g1"]?.subtitle == "Reply ready", "ChatGPT finished")
check(r["dot:room"]?.status == "running" && r["dot:room"]?.subtitle.contains("working") == true, "Dot: the quick reply doesn't end the turn")
append(log, orbit(24.9, "client.pubsub_received", "unmatched", "undefined") + orbit(20, "client.round_trip", "timeout", "r1"))
r = await snapshot()
check(r["dot:room"]?.status == "running", "Dot: a repeated message and a timeout don't end the turn")
append(log, orbit(3, "client.pubsub_received", "unmatched", "undefined"))
r = await snapshot()
check(r["dot:room"]?.status == "idle" && r["dot:room"]?.subtitle == "Sent a message", "Dot: the next message ends the turn")

append(log, orbit(2, "client.send", "started", "r2") + orbit(1.5, "client.pubsub_received", "success", "r2") + orbit(1, "client.round_trip", "timeout", "r1"))
r = await snapshot()
check(r["dot:room"]?.status == "running", "the timeout of an old request doesn't end the new one")
append(log, orbit(0.9, "client.pubsub_received", "unmatched", "undefined"))
r = await snapshot()
check(r["dot:room"]?.status == "running", "Dot: acknowledgement of the new request")
// Real status (DotMonitor): overrides the inference.
func withStatus(_ working: Bool, _ text: String = "", room: String = "room", readAgo: Double = 0) async -> [String: Session] {
    let s = DotStatus(room: room, working: working, needsInput: false, text: text, since: now, at: now - readAgo * 1000)
    return Dictionary(uniqueKeysWithValues: await reader.read(appRunning: true, dotStatus: s, now: now).map { ($0.id, $0) })
}
var d = await withStatus(false)
check(d["dot:room"]?.status == "idle" && d["dot:room"]?.subtitle == "Sent a message", "real status active: the quick reply was all there was")
d = await withStatus(true, "Reading files")
check(d["dot:room"]?.status == "running" && d["dot:room"]?.subtitle == "Reading files", "real status working, with its text")
d = await withStatus(false, readAgo: 60)
check(d["dot:room"]?.status == "running", "a stale real status doesn't count: back to the inference")
d = await withStatus(true, "Working…", room: "other")
check(d["dot:other"]?.status == "running" && d["dot:other"]?.subtitle == "Working…", "a request made outside this Mac shows up")
d = await withStatus(false, room: "other")
check(d["dot:other"] == nil, "an idle Dot with no conversation here creates no row")
func live(_ t: [String: Any]?) -> DotStatus? { DotStatus(room: "room", thread: t, previous: nil, now: now) }
check(live(nil)?.working == false && live(["stream_state": "attaching"]) == nil, "no active thread means idle; while attaching, unknown")
check(live(["stream_state": "attached", "is_active": true])?.text == "Thinking…", "active without a label: thinking")
check(live(["stream_state": "attached", "is_active": true, "activity_status": ["status_type": "Searching", "status_label": "Reading the site"]])?.text == "Reading the site", "active with a label")
check(live(["stream_state": "attached", "is_active": true, "activity_status": ["status_type": "Needs input", "status_label": ""]])?.needsInput == true, "needs you")
check(live(["stream_state": "attached", "is_active": false, "activity_status": ["status_type": "Working", "status_label": "x"]])?.working == false, "an old label with is_active false doesn't count")
let later = Dictionary(uniqueKeysWithValues: await reader.read(appRunning: true, now: now + 601_000).map { ($0.id, $0) })
check(later["dot:room"]?.status == "idle" && later["dot:room"]?.updatedAt == r["dot:room"]?.updatedAt, "Dot: 10 min without another message ends the turn, without counting as news")
append(log, "\(t(-5)) info [desktop-notifications] show notification actionCount=0 kind=agent-message notificationId=orbit-message-[\"c\",\"u\",\"room\",\"m\"]\n")
r = await snapshot()
check(r["dot:room"]?.status == "idle", "a Dot notification counts as a reply")

sql("sqlite/codex.db", "INSERT INTO active_chat_turns VALUES ('g1',\(Int(now)))")
r = await snapshot(app: false)
check(r["chatgpt:g1"]?.status != "running", "with ChatGPT closed, nothing is replying")

// A conversation on the web: not in `active_chat_turns`, only the server knows.
sql("sqlite/codex.db", "DELETE FROM active_chat_turns; INSERT INTO local_thread_catalog VALUES ('chatgpt:c:u','web','Web',\(now / 1000 - 120),0,NULL)")
func web(_ s: [String: Bool] = [:], app: Bool = true, after: Double = 0) async -> Session? {
    await reader.read(appRunning: app, streaming: s, now: now + after * 1000).first { $0.id == "chatgpt:web" }
}
var w = await web()
var ask = await reader.unknownChats(now: now)
check(w?.status == "done" && ask.contains("web") && !ask.contains("g2"), "web: asks the server about recent conversations only")
w = await web(["web": true])
check(w?.status == "running" && w?.turnStartedAt == w?.startedAt, "web: replying, since the conversation changed")
w = await web(app: false, after: 20)
check(w?.status == "running", "web: keeps replying between answers and with ChatGPT closed")
w = await web(["web": false], after: 30)
check(w?.status == "idle" && w?.subtitle == "Reply ready", "web: finished")
ask = await reader.unknownChats(now: now + 30_000)
check(!ask.contains("web"), "web: doesn't ask again until the conversation changes")
sql("sqlite/codex.db", "UPDATE local_thread_catalog SET source_updated_at = \(now / 1000 + 40) WHERE thread_id = 'web'")
_ = await web(after: 41)
ask = await reader.unknownChats(now: now + 41_000)
check(ask.contains("web"), "web: asks again when it changes")
_ = await web(["web": true], after: 42)
w = await web(after: 110)
check(w?.status == "done", "web: with no answer from the server for 1 min, neither replying nor ready")

let empty = await OpenAIReader(home: root.appendingPathComponent("nothing"), logs: root.appendingPathComponent("nothing")).read(appRunning: true)
check(empty.isEmpty, "a Mac without ChatGPT or Codex")

try? FileManager.default.removeItem(at: root)
finish()
