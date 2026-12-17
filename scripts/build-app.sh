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
  <string>0.3.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
PLIST

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/QuotaTray"
chmod +x "$APP_BUNDLE/Contents/MacOS/QuotaTray"
echo "==> Built: $APP_BUNDLE"

if [[ "${1:-}" == "--install" ]]; then
  BASE_DIR="$HOME/.local/share/quotatray"
  mkdir -p "$BASE_DIR/bin"
  rm -rf "$BASE_DIR/QuotaTray.app"
  cp -R "$APP_BUNDLE" "$BASE_DIR/QuotaTray.app"
  cp "$ROOT_DIR/scripts/collect_quotas.py" "$BASE_DIR/bin/collect_quotas.py"
  chmod +x "$BASE_DIR/bin/collect_quotas.py"
  launchctl kickstart -k "gui/$(id -u)/local.quotatray.tray" 2>/dev/null || true
  echo "==> Deployed to $BASE_DIR and restarted local.quotatray.tray"
fi
