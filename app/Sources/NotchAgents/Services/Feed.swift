import Foundation

/// Response of the optional `GET /feed`: what is waiting for you and what was delivered today.
/// The collector in this repository doesn't serve it; a custom one can (`"feed": true` in config.json).
/// The JSON keys are in Portuguese because that is the format existing collectors already send.
/// Only the fields the panel uses; the rest is ignored.
struct Feed: Decodable, Equatable {
    struct PendingItem: Decodable, Equatable {
        let id: String
        let title: String
        private enum CodingKeys: String, CodingKey { case id, title = "titulo" }
    }
    struct Delivery: Decodable, Equatable {
        let id: String
        let card: String
        let title: String
        private enum CodingKeys: String, CodingKey { case id, card, title = "titulo" }
    }
    let pending: [PendingItem]
    let deliveries: [Delivery]
    private enum CodingKeys: String, CodingKey { case pending = "pendencias", deliveries = "entregas" }
}

/// An alert to show: a new pending item or a new delivery.
struct FeedAlert: Equatable, Identifiable {
    enum Kind: Equatable { case pending, delivery }
    let kind: Kind
    let id: String
    let text: String
}

/// Feed ids that already became alerts (id -> last time, in ms, the id was in the feed). Saved to disk, so alerts
/// don't repeat after a restart. `primed` only becomes true after the first feed is read: that first one just
/// records what already existed, without alerting about the past.
struct FeedSeen: Codable, Equatable {
    var primed = false
    var pending: [String: Double] = [:]
    var deliveries: [String: Double] = [:]
}

enum FeedTracker {
    /// How long an id is remembered after leaving the feed. If the same item comes back later than that, it alerts again;
    /// if it merely flickered (a machine that misses a heartbeat for an instant), it doesn't.
    static let forgetAfter: Double = 24 * 3600_000

    /// Compares the feed with what was already seen and returns the new alerts, pending items before deliveries.
    static func update(_ seen: inout FeedSeen, with feed: Feed, now: Double) -> [FeedAlert] {
        var alerts: [FeedAlert] = []
        let first = !seen.primed
        for p in feed.pending {
            if seen.pending[p.id] == nil && !first { alerts.append(FeedAlert(kind: .pending, id: p.id, text: p.title)) }
            seen.pending[p.id] = now
        }
        for d in feed.deliveries {
            if seen.deliveries[d.id] == nil && !first { alerts.append(FeedAlert(kind: .delivery, id: d.id, text: "\(d.card) · \(d.title)")) }
            seen.deliveries[d.id] = now
        }
        seen.pending = seen.pending.filter { now - $0.value < forgetAfter }
        seen.deliveries = seen.deliveries.filter { now - $0.value < forgetAfter }
        seen.primed = true
        return alerts
    }
}

/// Where the seen ids live: next to the config (`NOTCH_CONFIG` points elsewhere, to test without touching the real one).
enum FeedSeenFile {
    static var url: URL { Config.path.deletingLastPathComponent().appendingPathComponent("feed-seen.json") }

    static func read() -> FeedSeen {
        guard let d = try? Data(contentsOf: url), let v = try? JSONDecoder().decode(FeedSeen.self, from: d) else { return FeedSeen() }
        return v
    }

    static func write(_ v: FeedSeen) {
        guard let d = try? JSONEncoder().encode(v) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
    }
}
