#!/bin/sh
# Install, inspect, or uninstall a macOS LaunchAgent that keeps
# `rex do bark-notify.lua --all` running in the background.
set -eu

LABEL="com.rex.bark-notify"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG_DIR="$HOME/Library/Logs/rex-bark-notify"
REPO_DIR="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)"
SCRIPT_PATH="$REPO_DIR/bark-notify.lua"

find_rex() {
  if [ -n "${REX_BIN:-}" ] && [ -x "$REX_BIN" ]; then
    printf '%s\n' "$REX_BIN"
    return
  fi
  if command -v rex >/dev/null 2>&1; then
    command -v rex
    return
  fi
  MAC_REX="/Applications/Rex.app/Contents/Helpers/Rex Server.rex/Contents/MacOS/rex"
  if [ -x "$MAC_REX" ]; then
    printf '%s\n' "$MAC_REX"
    return
  fi
  echo "Error: cannot find rex CLI. Set REX_BIN=/path/to/rex and retry." >&2
  exit 1
}

xml_escape() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'
}

cmd="${1:-install}"
UID_NUM="$(id -u)"

case "$cmd" in
  install)
    REX_BIN_PATH="$(find_rex)"
    mkdir -p "$HOME/Library/LaunchAgents" "$LOG_DIR"
    CONFIG_ARG=""
    if [ -n "${REX_BARK_CONFIG:-}" ]; then
      CONFIG_ARG="    <string>config=$(xml_escape "$REX_BARK_CONFIG")</string>"
    fi
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(xml_escape "$REX_BIN_PATH")</string>
    <string>do</string>
    <string>$(xml_escape "$SCRIPT_PATH")</string>
    <string>--all</string>
$CONFIG_ARG
  </array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>5</integer>
  <key>StandardOutPath</key>
  <string>$(xml_escape "$LOG_DIR/stdout.log")</string>
  <key>StandardErrorPath</key>
  <string>$(xml_escape "$LOG_DIR/stderr.log")</string>
</dict>
</plist>
EOF
    # Remove any blank line inside ProgramArguments when REX_BARK_CONFIG is unset.
    sed -i '' '/^[[:space:]]*$/d' "$PLIST"
    launchctl bootout "gui/$UID_NUM" "$PLIST" >/dev/null 2>&1 || true
    launchctl bootstrap "gui/$UID_NUM" "$PLIST"
    echo "Installed and started $LABEL"
    echo "Plist: $PLIST"
    echo "Logs:  $LOG_DIR/stderr.log"
    ;;
  uninstall)
    launchctl bootout "gui/$UID_NUM" "$PLIST" >/dev/null 2>&1 || true
    rm -f "$PLIST"
    echo "Uninstalled $LABEL"
    ;;
  status)
    launchctl print "gui/$UID_NUM/$LABEL" 2>&1 || echo "$LABEL is not loaded"
    ;;
  *)
    echo "Usage: $0 [install|uninstall|status]" >&2
    exit 2
    ;;
esac
