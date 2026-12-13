#!/bin/sh
# Builds Displayit.app (the Mac side) into build/.
set -e
cd "$(dirname "$0")"
APP=build/Displayit.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -target "$(uname -m)-apple-macosx14.0" -O -swift-version 5 -import-objc-header Mac/VirtualDisplay.h Mac/main.swift Mac/Viewer.swift Mac/FrameFinder.swift Mac/Audio.swift Mac/MacUI.swift Mac/Social.swift -o "$APP/Contents/MacOS/Displayit"
cp Mac/index.html Mac/resolve_info.py Mac/Displayit.icns "$APP/Contents/Resources/"
cp Brand/WebIcon-1024.png "$APP/Contents/Resources/icon.png"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Displayit</string>
<key>CFBundleIdentifier</key><string>app.displayit.mac</string>
<key>CFBundleExecutable</key><string>Displayit</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.1</string>
<key>CFBundleVersion</key><string>4</string>
<key>CFBundleIconFile</key><string>Displayit</string>
<key>NSHumanReadableCopyright</key><string>© 2026 Masrur Ahmed. All rights reserved.</string>
<key>NSAppleEventsUsageDescription</key><string>Displayit turns on DaVinci Resolve's Video Clean Feed so it can send the exact video frame to your iPhone.</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
# Sign with your Apple Development certificate if you have one, so macOS keeps the
# Screen Recording permission when Displayit is rebuilt.
ID=-
if [ "${DISPLAYIT_DISTRIBUTION:-0}" != 1 ]; then
  ID=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
fi
codesign --force -s "${ID:--}" "$APP"
echo "Built $(pwd)/$APP"
