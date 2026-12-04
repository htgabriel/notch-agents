import Foundation

struct Config: Decodable {
    var url: String = "http://127.0.0.1:8787"
    var token: String = ""
    var sshHost: String? = nil   // host used to open sessions on the collector's machine (default: the host reported by the hook)
    var openai: Bool = true      // Codex sessions, ChatGPT conversations and Dot, read from ChatGPT.app's local files
    var dotStatus: Bool = false  // Dot's real status through ChatGPT's internal API (requires signing in); only starts if there is a Dot in the list
    var chats: Bool = false      // also follow claude.ai conversations (internal API, requires signing in)
    var sshHosts: [String: String] = [:]   // source -> ssh host used to open sessions on other machines (e.g. "my-pc": "user@my-pc")
    var feed: Bool = false       // alerts for pending items and deliveries, from a collector that serves GET /feed
    var previousAfterMinutes: Double = 15   // a session stopped for longer than this moves to "Earlier"

    /// `NOTCH_CONFIG` points to another file (to test against another collector without touching the real config).
    static var path: URL {
        if let p = ProcessInfo.processInfo.environment["NOTCH_CONFIG"], !p.isEmpty { return URL(fileURLWithPath: p) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/notch-agents/config.json")
    }

    static func load() -> Config {
        let path = Config.path
        guard let data = try? Data(contentsOf: path),
              let cfg = try? JSONDecoder().decode(Config.self, from: data) else {
            NSLog("notch-agents: no readable config at \(path.path); using defaults")
            return Config()
        }
        return cfg
    }

    /// Changes one key of the file and keeps everything else in it. A file that exists but can't be read is left alone.
    static func save(_ key: String, _ value: Any) throws {
        var all: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: path.path) {
            guard let old = try JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            all = old
        }
        all[key] = value
        let data = try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try data.write(to: path, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path.path)   // it holds the token
    }

    private enum CodingKeys: String, CodingKey { case url, token, sshHost, chats, openai, dotStatus, previousAfterMinutes, sshHosts, feed }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? url
        token = try c.decodeIfPresent(String.self, forKey: .token) ?? token
        sshHost = try c.decodeIfPresent(String.self, forKey: .sshHost)
        chats = try c.decodeIfPresent(Bool.self, forKey: .chats) ?? false
        openai = try c.decodeIfPresent(Bool.self, forKey: .openai) ?? openai
        dotStatus = try c.decodeIfPresent(Bool.self, forKey: .dotStatus) ?? dotStatus
        sshHosts = try c.decodeIfPresent([String: String].self, forKey: .sshHosts) ?? [:]
        feed = try c.decodeIfPresent(Bool.self, forKey: .feed) ?? feed
        previousAfterMinutes = try c.decodeIfPresent(Double.self, forKey: .previousAfterMinutes) ?? previousAfterMinutes
    }
}
