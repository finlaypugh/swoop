#!/usr/bin/env bash
# Build a release binary and wrap it in a menu bar app bundle at dist/Swoop.app.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

swift build -c release
bin="$(swift build -c release --show-bin-path)"

rm -rf dist/Swoop.app
mkdir -p dist/Swoop.app/Contents/MacOS dist/Swoop.app/Contents/Resources
cp "$bin/Swoop" dist/Swoop.app/Contents/MacOS/Swoop

cat > dist/Swoop.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>app.swoop.Swoop</string>
    <key>CFBundleName</key>
    <string>Swoop</string>
    <key>CFBundleExecutable</key>
    <string>Swoop</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Swoop listens while you hold the talk key.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Swoop turns your speech into commands on this Mac.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>Swoop looks at the front window when a task needs it.</string>
</dict>
</plist>
PLIST

codesign --force --sign - dist/Swoop.app
echo "Built dist/Swoop.app"
