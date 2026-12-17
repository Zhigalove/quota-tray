#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/.build/QuotaTray.app"

echo "==> Building QuotaTray (release)"
cd "$ROOT_DIR"
swift build -c release

BIN_PATH="$ROOT_DIR/.build/release/QuotaTray"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"

cat > "$APP_BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key>
  <string>QuotaTray</string>
  <key>CFBundleIdentifier</key>
  <string>local.quotatray.app</string>
  <key>CFBundleName</key>
  <string>QuotaTray</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.2.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
PLIST

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/QuotaTray"
chmod +x "$APP_BUNDLE/Contents/MacOS/QuotaTray"
echo "==> Built: $APP_BUNDLE"

if [[ "${1:-}" == "--install" ]]; then
  TARGET_BIN="$HOME/.local/share/codexbar-acp/CodexBarAgyTray.app/Contents/MacOS/CodexBarAgyTray"
  mkdir -p "$(dirname "$TARGET_BIN")"
  cp "$BIN_PATH" "$TARGET_BIN"
  chmod +x "$TARGET_BIN"
  launchctl kickstart -k "gui/$(id -u)/local.codexbar-acp.tray"
  echo "==> Deployed and restarted local.codexbar-acp.tray"
fi
