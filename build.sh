#!/bin/bash
# Builds Peek (menu-bar app, no Dock icon), installs it to /Applications and relaunches it.
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Peek.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"

swiftc -O -swift-version 5 -target arm64-apple-macos14 Sources/*.swift -o "$APP/Contents/MacOS/Peek"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>local.peek</string>
    <key>CFBundleName</key><string>Peek</string>
    <key>CFBundleExecutable</key><string>Peek</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
EOF

codesign --force --sign - "$APP"
echo "Built $APP"

# Install: replace the copy in /Applications and restart it.
pkill -x Peek 2>/dev/null && sleep 1 || true
rm -rf /Applications/Peek.app
cp -R "$APP" /Applications/
open /Applications/Peek.app
echo "Installed and relaunched /Applications/Peek.app"
