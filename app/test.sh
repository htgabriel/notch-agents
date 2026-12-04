#!/bin/zsh
# Builds and runs the app's tests: standalone programs in tests/, because XCTest needs the full Xcode.
set -euo pipefail
cd "$(dirname "$0")"
S=Sources/NotchAgents
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
t() { local n=$1; shift; echo "== $n"; swiftc -suppress-warnings -o "$OUT/$n" "$@" tests/Check.swift "tests/$n/main.swift"; "$OUT/$n"; }
SESSION=($S/Models/Session.swift $S/Services/ChatMonitor.swift $S/Services/LoginWindow.swift)
t feed $S/Services/Feed.swift $S/Models/Config.swift
t config $S/Models/Config.swift
t order $SESSION
t terminate $S/Services/SessionTerminator.swift
t terminal $SESSION $S/Models/Config.swift $S/Services/TerminalScript.swift
t openai $SESSION $S/Services/OpenAIReader.swift
