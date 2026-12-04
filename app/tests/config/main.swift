// Changing a preference from the panel without losing the rest of config.json.
import Foundation

let file = FileManager.default.temporaryDirectory.appendingPathComponent("notch-config-\(UUID().uuidString).json")
setenv("NOTCH_CONFIG", file.path, 1)
defer { try? FileManager.default.removeItem(at: file) }

try Data(#"{"url":"http://10.0.0.5:8787","token":"t","mine":[1,2],"sshHosts":{"pc":"me@pc"}}"#.utf8).write(to: file)
try Config.save("chats", true)
let c = Config.load()
check(c.chats && c.url == "http://10.0.0.5:8787" && c.token == "t" && c.sshHosts == ["pc": "me@pc"], "changes the key and keeps the others")
let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
check(raw?["mine"] as? [Int] == [1, 2], "keeps keys the app doesn't know")
check(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600, "only the user can read the file")
try Config.save("chats", false)
check(!Config.load().chats, "turns it back off")

try Data("{ broken".utf8).write(to: file)
check((try? Config.save("chats", true)) == nil, "refuses an invalid file")
check(try String(contentsOf: file, encoding: .utf8) == "{ broken", "and leaves it as it was")
finish()
