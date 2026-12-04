// Which feed items become alerts.
import Foundation

func decode(_ json: String) -> Feed? { try? JSONDecoder().decode(Feed.self, from: Data(json.utf8)) }
func feed(_ p: [String] = [], _ d: [String] = []) -> Feed {
    Feed(pending: p.map { .init(id: $0, title: "item \($0)") },
         deliveries: d.map { .init(id: $0, card: "ABC-\($0)", title: "delivery \($0)") })
}
let H = 3600_000.0
var v = FeedSeen()

check(FeedTracker.update(&v, with: feed(["a", "b"], ["x"]), now: 0).isEmpty, "the first read doesn't alert about the past")
check(v.primed && v.pending.count == 2 && v.deliveries.count == 1, "the first read records the ids")
check(FeedTracker.update(&v, with: feed(["a", "b"], ["x"]), now: 15_000).isEmpty, "the same feed doesn't alert")

var alerts = FeedTracker.update(&v, with: feed(["a", "b", "c"], ["x"]), now: 30_000)
check(alerts.map(\.id) == ["c"] && alerts[0].kind == .pending && alerts[0].text == "item c", "a new pending item alerts")
alerts = FeedTracker.update(&v, with: feed(["a", "b", "c"], ["x", "y"]), now: 45_000)
check(alerts.count == 1 && alerts[0].kind == .delivery && alerts[0].text == "ABC-y · delivery y", "a new delivery alerts with card and title")
check(FeedTracker.update(&v, with: feed(["a", "b", "c"], ["x", "y"]), now: 60_000).isEmpty, "doesn't repeat on the next update")

// restart: write and read back
let saved = try! JSONEncoder().encode(v)
var after = try! JSONDecoder().decode(FeedSeen.self, from: saved)
check(FeedTracker.update(&after, with: feed(["a", "b", "c"], ["x", "y"]), now: 75_000).isEmpty, "doesn't repeat after a restart")
check(FeedTracker.update(&after, with: feed(["a", "b", "c", "d"], ["x", "y"]), now: 90_000).count == 1, "still alerts about new items after a restart")

// flickering: gone and back within 24 h doesn't alert; back after 24 h does
_ = FeedTracker.update(&after, with: feed(["a"], ["x", "y"]), now: 2 * H)
check(FeedTracker.update(&after, with: feed(["a", "b"], ["x", "y"]), now: 3 * H).isEmpty, "a flickering item doesn't alert again")
_ = FeedTracker.update(&after, with: feed(["a"], ["x", "y"]), now: 4 * H)
_ = FeedTracker.update(&after, with: feed(["a"], ["x", "y"]), now: 30 * H)
check(FeedTracker.update(&after, with: feed(["a", "b"], ["x", "y"]), now: 31 * H).count == 1, "an item that comes back after 24 h alerts")

var empty = FeedSeen()
_ = FeedTracker.update(&empty, with: feed(), now: 0)
check(FeedTracker.update(&empty, with: feed(["n"]), now: 15_000).count == 1, "empty first read: the next pending item alerts")

// The collector's JSON, whose keys are in Portuguese, with fields the panel ignores
let f = decode(#"{"now":1,"desde":0,"pendencias":[{"id":"card:ABC-214:aguarda","tipo":"card","titulo":"ABC-214 is waiting","detalhe":"x","at":1}],"entregas":[{"id":"entrega:ABC-216:5","card":"ABC-216","titulo":"Filter","at":5}]}"#)
check(f?.pending.first?.title == "ABC-214 is waiting" && f?.deliveries.first?.card == "ABC-216" && f?.deliveries.first?.title == "Filter", "decodes the collector's JSON")
check(decode("<html>") == nil, "an invalid body doesn't decode")
finish()
