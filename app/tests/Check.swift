import Foundation

private var failures = 0

func check(_ ok: Bool, _ name: String) {
    if !ok { failures += 1 }
    print(ok ? "ok: \(name)" : "FAILED: \(name)")
}

func finish() -> Never {
    print(failures == 0 ? "all good" : "\(failures) failure(s)")
    exit(failures == 0 ? 0 : 1)
}
