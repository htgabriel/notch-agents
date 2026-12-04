#!/bin/zsh
# Installs NotchAgents.app in /Applications and registers it to open at login.
# Usually called by setup.js, which also takes care of the collector and the hooks.
# From a clone it builds the app; the released package already brings it built.
# Usage: app/install.sh              installs or updates
#        app/install.sh uninstall    removes the app and its login item
set -euo pipefail
cd "$(dirname "$0")"

APP=/Applications/NotchAgents.app
ID=io.github.htgabriel.notch-agents
AGENT=~/Library/LaunchAgents/$ID.plist
DOMAIN=gui/$(id -u)

if [[ "${1:-}" != uninstall ]]; then
  # before touching what is installed: if it fails, the current app stays
  if [[ -d Sources ]]; then ./build.sh; fi
  codesign --verify NotchAgents.app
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

rm -rf "$APP"
ditto NotchAgents.app "$APP"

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
