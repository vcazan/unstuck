#!/bin/bash
# Build Unstuck, install it to ~/Applications and start it now and at every login.
#   scripts/install.sh              build, install, (re)start
#   scripts/install.sh --uninstall  stop it and remove the app and its login item
set -euo pipefail
cd "$(dirname "$0")/.."

APP="$HOME/Applications/Unstuck.app"
LABEL=com.vcazan.unstuck
AGENT="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

if [ "${1:-}" = "--uninstall" ]; then
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    rm -rf "$APP" "$AGENT"
    echo "Unstuck removed (history kept in ~/Library/Application Support/Unstuck)"
    exit 0
fi

if [ ! -f Resources/AppIcon.icns ]; then
    echo "drawing the app icon…"
    work=$(mktemp -d)
    swift scripts/make-icon.swift "$work/icon.png"
    mkdir "$work/AppIcon.iconset"
    for size in 16 32 128 256 512; do
        sips -z $size $size "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}.png" >/dev/null
        sips -z $((size * 2)) $((size * 2)) "$work/icon.png" --out "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$work/AppIcon.iconset" -o Resources/AppIcon.icns
    rm -rf "$work"
fi

echo "building…"
swift build -c release 2>&1 | grep -E "error|warning: |Compiling|Build complete" || true
[ -x .build/release/Unstuck ] || { echo "build failed"; exit 1; }

echo "installing to ${APP}…"
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$(dirname "$AGENT")"
cp .build/release/Unstuck "$APP/Contents/MacOS/Unstuck"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP" >/dev/null 2>&1

cat >"$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$APP/Contents/MacOS/Unstuck</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <dict>
        <key>SuccessfulExit</key>
        <false/>
    </dict>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/Unstuck.log</string>
</dict>
</plist>
EOF
launchctl bootstrap "$DOMAIN" "$AGENT"
echo "Unstuck is running (menu bar) and starts at login"
