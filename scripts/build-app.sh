#!/bin/sh
# Builds build/UsageBar.app (release, ad-hoc signed). Usage: scripts/build-app.sh [--install]
#   --install  also replaces /Applications/UsageBar.app (quitting a running copy first).
set -eu
cd "$(dirname "$0")/.."

swift build -c release
BIN="$(swift build -c release --show-bin-path)"
APP=build/UsageBar.app
VERSION=0.1.0

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/UsageBar" "$APP/Contents/MacOS/UsageBar"
cp -R "$BIN/UsageBar_UsageBar.bundle" "$APP/Contents/Resources/"
cp LICENSE NOTICE "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.usagebar</string>
  <key>CFBundleName</key><string>UsageBar</string>
  <key>CFBundleDisplayName</key><string>UsageBar</string>
  <key>CFBundleExecutable</key><string>UsageBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# A stable signing identity keeps macOS permissions (reading CodexBar's data) across rebuilds;
# ad-hoc signing ("-") makes every build look like a new app. Override with SIGN_ID=...
SIGN_ID="${SIGN_ID:-$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development|Developer ID Application/ {print $2; exit}')}"
codesign --force --sign "${SIGN_ID:--}" "$APP" >/dev/null
if [ -n "$SIGN_ID" ]; then echo "built $APP (developer identity)"; else echo "built $APP (ad-hoc)"; fi

if [ "${1:-}" = "--install" ]; then
  pkill -x UsageBar 2>/dev/null || true
  rm -rf /Applications/UsageBar.app
  cp -R "$APP" /Applications/
  echo "installed /Applications/UsageBar.app"
fi
