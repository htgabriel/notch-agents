#!/bin/zsh
# Builds NotchAgents.app, installs it in /Applications and registers it to open at login.
# Usually called by the root install.sh, which also takes care of the collector and the hooks.
# Usage: app/install.sh              installs or updates
#        app/install.sh uninstall    removes the app and its login item
set -euo pipefail
cd "$(dirname "$0")"

APP=/Applications/NotchAgents.app
ID=io.github.htgabriel.notch-agents
AGENT=~/Library/LaunchAgents/$ID.plist
DOMAIN=gui/$(id -u)

if [[ "${1:-}" != uninstall ]]; then
  xcrun --find swift >/dev/null 2>&1 || { echo "Apple's Command Line Tools are missing. Run: xcode-select --install" >&2; exit 1; }
  swift build -c release      # before touching what is installed: if it fails, the current app stays
fi

launchctl bootout $DOMAIN/$ID 2>/dev/null || true
# LaunchAgent from an older installation, with another identifier, pointing to the same app
for f in ~/Library/LaunchAgents/*.plist(N); do
  if [[ "$f" != "$AGENT" ]] && grep -qF "$APP/Contents/MacOS/NotchAgents" "$f"; then
    launchctl bootout $DOMAIN "$f" 2>/dev/null || true
    rm -f "$f"
  fi
done
pkill -x NotchAgents 2>/dev/null || true

if [[ "${1:-}" == uninstall ]]; then
  rm -rf "$APP" "$AGENT"
  echo "Removed."
  exit 0
fi

VERSION=$(date +%Y.%m.%d)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/NotchAgents "$APP/Contents/MacOS/NotchAgents"
cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$ID</string>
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
EOF
codesign --force --sign - "$APP"

# Opens at login and reopens if it crashes. To remove it for good: app/install.sh uninstall
mkdir -p ~/Library/LaunchAgents
cat > "$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$ID</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/NotchAgents</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
EOF
launchctl bootstrap $DOMAIN "$AGENT"
echo "Installed in $APP and registered to open at login ($ID)."
