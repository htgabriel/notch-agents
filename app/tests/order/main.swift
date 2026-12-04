// The order of the session list.
import Foundation

func s(_ id: String, turn: Double, touched: Double, status: String = "running", pending: Bool = false) -> Session {
    Session(id: id, source: "mac", host: nil, cwd: nil, project: nil, label: nil, transcriptPath: nil, status: status,
            lastPrompt: nil, lastMessage: nil, lastTool: nil,
            pending: pending ? Pending(id: "p", kind: "permission", tool: nil, summary: nil, questions: nil) : nil,
            startedAt: 0, updatedAt: touched, turnStartedAt: turn, idleSince: nil)
}
func order(_ l: [Session]) -> String { l.sorted(by: Session.before).map(\.id).joined() }

check(order([s("a", turn: 1, touched: 1), s("b", turn: 3, touched: 3), s("c", turn: 2, touched: 2)]) == "bca", "most recent turn first")
check(order([s("a", turn: 1, touched: 99), s("b", turn: 3, touched: 3), s("c", turn: 2, touched: 50)]) == "bca", "a new command doesn't change the order")
check(order([s("a", turn: 1, touched: 99, status: "idle"), s("b", turn: 3, touched: 3)]) == "ba", "finishing the turn doesn't change the order")
check(order([s("a", turn: 4, touched: 4), s("b", turn: 3, touched: 3)]) == "ab", "a new turn moves up")
check(order([s("a", turn: 1, touched: 1, pending: true), s("b", turn: 3, touched: 3)]) == "ab", "a pending request comes first")
check(order([s("a", turn: 1, touched: 1), s("b", turn: 1, touched: 2)]) == order([s("b", turn: 1, touched: 1), s("a", turn: 1, touched: 2)]), "a tie doesn't flicker")

// The row's time text
let start = Date(timeIntervalSince1970: 0)
func label(_ seconds: Double, _ status: String) -> String { s("a", turn: 0, touched: 0, status: status).timeLabel(at: start.addingTimeInterval(seconds)) }
check(label(42, "running") == "42s" && label(720, "running") == "12m" && label(3900, "running") == "1h 5m", "how long the turn has been running")
check(label(5, "idle") == "stopped just now" && label(720, "done") == "finished 12m ago" && label(7500, "error") == "failed 2h ago", "how long ago it stopped")

// The row's badge, from the collector's JSON
func badge(_ app: String) -> String? {
    let json = #"{"id":"a","source":"pc","status":"idle","startedAt":0,"updatedAt":0\#(app)}"#
    return (try? JSONDecoder().decode(Session.self, from: Data(json.utf8)))?.badge
}
check(badge("") == "PC" && badge(#","app":"CodeDen""#) == "PC · CodeDen", "the program shows next to the machine")
finish()
