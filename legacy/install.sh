#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BASE_DIR="$HOME/.local/share/codexbar-acp"
AGENTS_DIR="$HOME/Library/LaunchAgents"
UID_NUM="$(id -u)"

echo "==> Installing Quota Tray into $BASE_DIR"
mkdir -p "$BASE_DIR/bin" "$BASE_DIR/src" "$BASE_DIR/cwd" "$BASE_DIR/logs" "$BASE_DIR/state" "$BASE_DIR/second-home"
mkdir -p "$HOME/.local/bin" "$AGENTS_DIR"

cp -p "$SCRIPT_DIR/bin/CodexBarCLI" "$BASE_DIR/bin/CodexBarCLI"
cp -p "$SCRIPT_DIR/bin/collect_quotas.py" "$BASE_DIR/bin/collect_quotas.py"
cp -p "$SCRIPT_DIR/bin/quota_server.py" "$BASE_DIR/bin/quota_server.py"
cp -p "$SCRIPT_DIR/src/CodexBarAgyTray.swift" "$BASE_DIR/src/CodexBarAgyTray.swift"
chmod +x "$BASE_DIR/bin/CodexBarCLI" "$BASE_DIR/bin/collect_quotas.py" "$BASE_DIR/bin/quota_server.py"
ln -sf "$BASE_DIR/bin/CodexBarCLI" "$HOME/.local/bin/codexbar"

echo "==> Compiling CodexBarAgyTray.app"
APP_DIR="$BASE_DIR/CodexBarAgyTray.app"
mkdir -p "$APP_DIR/Contents/MacOS"
cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>CodexBarAgyTray</string>
  <key>CFBundleIdentifier</key>
  <string>local.codexbar-acp.tray</string>
  <key>CFBundleName</key>
  <string>CodexBarAgyTray</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
PLIST

swiftc -O \
  -framework AppKit -framework SwiftUI -framework Foundation \
  "$BASE_DIR/src/CodexBarAgyTray.swift" \
  -o "$APP_DIR/Contents/MacOS/CodexBarAgyTray"

echo "==> Writing LaunchAgents"
cat > "$AGENTS_DIR/local.codexbar-acp.collector.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.codexbar-acp.collector</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/python3</string>
    <string>$BASE_DIR/bin/collect_quotas.py</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>StartInterval</key>
  <integer>60</integer>
  <key>StandardOutPath</key>
  <string>$BASE_DIR/logs/collector.out.log</string>
  <key>StandardErrorPath</key>
  <string>$BASE_DIR/logs/collector.err.log</string>
</dict>
</plist>
PLIST

cat > "$AGENTS_DIR/local.codexbar-acp.server.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.codexbar-acp.server</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/python3</string>
    <string>$BASE_DIR/bin/quota_server.py</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$BASE_DIR/logs/server.out.log</string>
  <key>StandardErrorPath</key>
  <string>$BASE_DIR/logs/server.err.log</string>
</dict>
</plist>
PLIST

cat > "$AGENTS_DIR/local.codexbar-acp.tray.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.codexbar-acp.tray</string>
  <key>ProgramArguments</key>
  <array>
    <string>$APP_DIR/Contents/MacOS/CodexBarAgyTray</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>StandardOutPath</key>
  <string>$BASE_DIR/logs/tray.out.log</string>
  <key>StandardErrorPath</key>
  <string>$BASE_DIR/logs/tray.err.log</string>
</dict>
</plist>
PLIST

for label in local.codexbar-acp.collector local.codexbar-acp.server local.codexbar-acp.tray; do
  launchctl bootout "gui/$UID_NUM/$label" 2>/dev/null || true
  launchctl bootstrap "gui/$UID_NUM" "$AGENTS_DIR/$label.plist"
done

echo ""
echo "==> Done! Tray app started."
echo "Make sure your accounts are logged in on this Mac:"
echo "  1) Antigravity AN (primary account):"
echo "     agy login --status"
echo "  2) Antigravity A2 (secondary account):"
echo "     HOME=\"$BASE_DIR/second-home\" agy acp --login --gemini-dir \"$BASE_DIR/second-home/.gemini\" --app-data-dir antigravity-cli"
echo "  3) Codex & OpenCode Go: ensure codex / opencode are logged in."
echo "  4) Trigger initial refresh:"
echo "     /usr/bin/python3 \"$BASE_DIR/bin/collect_quotas.py\" --force"
