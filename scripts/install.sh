#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BASE_DIR="$HOME/.local/share/quotatray"
CONFIG_DIR="$HOME/.config/quotatray"
CONFIG_FILE="$CONFIG_DIR/config.json"
AGENTS_DIR="$HOME/Library/LaunchAgents"
UID_NUM="$(id -u)"

echo "==> Preparing directories in $BASE_DIR"
mkdir -p "$BASE_DIR/bin" "$BASE_DIR/state" "$BASE_DIR/cwd" "$BASE_DIR/logs" "$BASE_DIR/profiles"
mkdir -p "$CONFIG_DIR" "$AGENTS_DIR"

if [[ ! -f "$CONFIG_FILE" ]]; then
  cp "$ROOT_DIR/config.example.json" "$CONFIG_FILE"
  echo "==> Created default config at $CONFIG_FILE"
else
  echo "==> Keeping existing config at $CONFIG_FILE"
fi

"$ROOT_DIR/scripts/build-app.sh"

rm -rf "$BASE_DIR/QuotaTray.app"
cp -R "$ROOT_DIR/.build/QuotaTray.app" "$BASE_DIR/QuotaTray.app"
cp "$ROOT_DIR/scripts/collect_quotas.py" "$BASE_DIR/bin/collect_quotas.py"
chmod +x "$BASE_DIR/bin/collect_quotas.py"

PYTHON_BIN="/usr/bin/python3"
if [[ -x "/opt/homebrew/bin/python3" ]]; then
  PYTHON_BIN="/opt/homebrew/bin/python3"
fi

echo "==> Writing LaunchAgents (local.quotatray.collector, local.quotatray.tray)"
cat > "$AGENTS_DIR/local.quotatray.collector.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.quotatray.collector</string>
  <key>ProgramArguments</key>
  <array>
    <string>$PYTHON_BIN</string>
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

cat > "$AGENTS_DIR/local.quotatray.tray.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>local.quotatray.tray</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BASE_DIR/QuotaTray.app/Contents/MacOS/QuotaTray</string>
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

for label in local.quotatray.collector local.quotatray.tray; do
  launchctl bootout "gui/$UID_NUM/$label" 2>/dev/null || true
done
# launchd may still be tearing down the old job right after bootout.
for label in local.quotatray.collector local.quotatray.tray; do
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if ! launchctl print "gui/$UID_NUM/$label" >/dev/null 2>&1; then
      break
    fi
    sleep 0.2
  done
  launchctl bootstrap "gui/$UID_NUM" "$AGENTS_DIR/$label.plist"
done

echo ""
echo "==> QuotaTray installed and started!"
echo "Config:   $CONFIG_FILE"
echo "Logs:     $BASE_DIR/logs/"
echo "Refresh:  $PYTHON_BIN \"$BASE_DIR/bin/collect_quotas.py\" --force"
