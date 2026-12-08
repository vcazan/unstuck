#!/bin/bash
# Build a universal Unstuck.app (Apple silicon and Intel) and zip it for a GitHub release.
#   scripts/package.sh [version]    writes dist/Unstuck.app and dist/Unstuck.zip
# Without a signing identity the app is ad-hoc signed, and macOS asks people to approve it once in
# System Settings. Set UNSTUCK_SIGN_IDENTITY to a "Developer ID Application" identity to sign it
# properly, and UNSTUCK_NOTARY_PROFILE to a `notarytool store-credentials` profile to notarize it too.
set -euo pipefail
cd "$(dirname "$0")/.."

version="${1:-$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)}"
build=$(git rev-list --count HEAD 2>/dev/null || echo 1)

echo "building Unstuck ${version} (${build}) for Apple silicon and Intel…"
swift build -c release --arch arm64 --arch x86_64 2>&1 | grep -E "error|warning: |Build complete" || true
binary="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Unstuck"
[ -x "$binary" ] || { echo "build failed"; exit 1; }

app=dist/Unstuck.app
rm -rf dist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/Unstuck"
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
/usr/libexec/PlistBuddy -c "Set CFBundleShortVersionString ${version}" -c "Set CFBundleVersion ${build}" "$app/Contents/Info.plist"

if [ -n "${UNSTUCK_SIGN_IDENTITY:-}" ]; then
    codesign --force --options runtime --timestamp --sign "$UNSTUCK_SIGN_IDENTITY" "$app"
else
    codesign --force --sign - "$app"
fi
ditto -c -k --keepParent "$app" dist/Unstuck.zip

if [ -n "${UNSTUCK_NOTARY_PROFILE:-}" ]; then
    echo "notarizing (usually a few minutes)…"
    xcrun notarytool submit dist/Unstuck.zip --keychain-profile "$UNSTUCK_NOTARY_PROFILE" --wait
    xcrun stapler staple "$app"
    rm dist/Unstuck.zip
    ditto -c -k --keepParent "$app" dist/Unstuck.zip
fi

echo "wrote dist/Unstuck.zip ($(lipo -archs "$app/Contents/MacOS/Unstuck"))"
shasum -a 256 dist/Unstuck.zip
