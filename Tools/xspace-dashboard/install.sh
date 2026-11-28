#!/bin/zsh
# Installs the Chotta Tirri dashboard as a LaunchAgent (starts at login, restarts if it stops). Local network only, port 8787.
set -e
HERE=${0:A:h}
DASH="$HOME/Library/Application Support/VelloXSpace/dashboard"
PLIST="$HOME/Library/LaunchAgents/com.vellionix.xspace-dashboard.plist"
mkdir -p "$DASH" "$HOME/Library/LaunchAgents"
swiftc -O "$HERE/bravemic.swift" -o "$DASH/bravemic"
cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>com.vellionix.xspace-dashboard</string>
<key>ProgramArguments</key><array><string>/usr/bin/python3</string><string>$HERE/server.py</string><string>--port</string><string>8787</string></array>
<key>WorkingDirectory</key><string>$HERE</string>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>StandardOutPath</key><string>$DASH/server.log</string>
<key>StandardErrorPath</key><string>$DASH/server.log</string>
</dict></plist>
PL
launchctl bootout "gui/$(id -u)/com.vellionix.xspace-dashboard" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "Dashboard: http://$(scutil --get LocalHostName).local:8787  code file: $HOME/Library/Application Support/VelloXSpace/dashboard-code.txt"
