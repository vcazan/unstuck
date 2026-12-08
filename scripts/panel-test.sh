#!/bin/bash
# Opens the real menu bar panel from a throwaway copy of Unstuck and checks the window always fits its
# content as cards come and go. The copy gets its own bundle ID and never starts the monitor.
#   scripts/panel-test.sh                 run the checks
#   scripts/panel-test.sh out.png         also save a picture of the panel with three cards
set -uo pipefail
cd "$(dirname "$0")/.."

swift build 2>&1 | grep -E "error|warning: " || true
[ -x .build/debug/Unstuck ] || { echo "build failed"; exit 1; }

work=$(mktemp -d)
copy="$work/UnstuckPanelTest.app"
mkdir -p "$copy/Contents/MacOS"
cp .build/debug/Unstuck "$copy/Contents/MacOS/Unstuck"
sed -e 's#<string>com.vcazan.unstuck</string>#<string>com.vcazan.unstuck.paneltest</string>#' Resources/Info.plist >"$copy/Contents/Info.plist"
codesign --force --sign - "$copy" >/dev/null 2>&1

echo "[$(date '+%H:%M:%S')] panel test starting, takes about 10 s"
PANEL_TEST_CAPTURE="${1:-}" "$copy/Contents/MacOS/Unstuck" --panel-test 2>&1 | grep -v -e '^\s*$' -e sandbox_extension &
pid=$!
for second in $(seq 1 60); do
    sleep 1
    kill -0 "$pid" 2>/dev/null || break
    [ $((second % 10)) -eq 0 ] && echo "[$(date '+%H:%M:%S')] still running (${second} s)"
done
if kill -0 "$pid" 2>/dev/null; then
    echo "[$(date '+%H:%M:%S')] stuck after 60 s, stopping it"
    pkill -f 'UnstuckPanelTes[t].app/Contents/MacOS/Unstuck'
fi
wait "$pid" 2>/dev/null
status=$?
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$copy" 2>/dev/null
rm -rf "$work"
exit $status
