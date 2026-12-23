#!/usr/bin/env bash
# Build a release binary and wrap it in a menu bar app bundle at dist/Swoop.app.
# Extra arguments go to "swift build". CI passes "-Xswiftc -warnings-as-errors"; a build on another Mac does not, so that
# a newer compiler with new warnings can still build the app.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root"

swift build -c release "$@"
bin="$(swift build -c release "$@" --show-bin-path)"

rm -rf dist/Swoop.app
mkdir -p dist/Swoop.app/Contents/MacOS dist/Swoop.app/Contents/Resources
cp "$bin/Swoop" dist/Swoop.app/Contents/MacOS/Swoop

# Without an icon the app still works, so a failure here does not stop the build.
if swift scripts/icon.swift dist/Swoop.iconset \
    && iconutil -c icns dist/Swoop.iconset -o dist/Swoop.app/Contents/Resources/Swoop.icns; then :; else
    echo "No app icon was made."
fi
rm -rf dist/Swoop.iconset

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
    <key>CFBundleIconFile</key>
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
    <key>NSScreenCaptureUsageDescription</key>
    <string>Swoop may take a picture of the screen. It can show the whole display and is sent to Claude.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Swoop turns your speech into commands on this Mac.</string>
</dict>
</plist>
PLIST

# So that "Update Swoop" knows where to build from. Recorded before signing, which seals this file.
/usr/libexec/PlistBuddy -c "Add :SwoopSourceFolder string $root" dist/Swoop.app/Contents/Info.plist \
    || echo "No source folder recorded, so the app cannot update itself."

# With a certificate from scripts/make-certificate.sh the app keeps its identity, and so its permissions, across builds.
# Without one it is signed ad hoc, and after an update macOS may ask for the permissions again.
identity="-"
if security find-identity -v -p codesigning 2>/dev/null | grep -q '"Swoop Local Signing"'; then
    identity="Swoop Local Signing"
fi
codesign --force --sign "$identity" dist/Swoop.app
codesign --verify --strict --verbose=2 dist/Swoop.app
echo "Built dist/Swoop.app"
