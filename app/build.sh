#!/bin/zsh
# Builds app/NotchAgents.app, with the version from package.json.
# Usage: app/build.sh                for this Mac
#        app/build.sh --universal    for Apple silicon and Intel (needs the full Xcode)
set -euo pipefail
cd "$(dirname "$0")"

xcrun --find swift >/dev/null 2>&1 || { echo "Apple's Command Line Tools are missing. Run: xcode-select --install" >&2; exit 1; }
VERSION=$(node -p 'require("../package.json").version')
ARGS=(-c release)
[[ "${1:-}" == --universal ]] && ARGS+=(--arch arm64 --arch x86_64)
swift build $ARGS
BIN=$(swift build $ARGS --show-bin-path)

APP=NotchAgents.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS
cp "$BIN/NotchAgents" $APP/Contents/MacOS/
cat > $APP/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.htgabriel.notch-agents</string>
  <key>CFBundleName</key><string>NotchAgents</string>
  <key>CFBundleDisplayName</key><string>Notch Agents</string>
  <key>CFBundleExecutable</key><string>NotchAgents</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Brings forward the terminal tab where the Claude Code session is open.</string>
  <key>NSLocalNetworkUsageDescription</key><string>Connects to the notch-agents collector on your private network.</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict></plist>
PLIST
codesign --force --sign - $APP
