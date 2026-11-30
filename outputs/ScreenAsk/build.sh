#!/bin/zsh
set -eu
cd "${0:A:h}"
app="ScreenAsk.app/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
mkdir -p ../../work/screenask/app-module-cache
swiftc -target "$(uname -m)-apple-macos14.0" -module-cache-path ../../work/screenask/app-module-cache ScreenAsk.swift Capture.swift CaptureHotKey.swift FloatingQuestionPanel.swift PinnedImage.swift -framework AppKit -framework Carbon -framework UniformTypeIdentifiers -framework ScreenCaptureKit -o "$app/MacOS/ScreenAsk"
cp backend.py "$app/Resources/backend.py"
cp ../codex-vision-test.png "$app/Resources/example.png"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ScreenAsk</string>
<key>CFBundleIdentifier</key><string>local.screenask.trial</string>
<key>CFBundleName</key><string>ScreenAsk</string>
<key>CFBundleDisplayName</key><string>ScreenAsk</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.4</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - ScreenAsk.app
echo "Built ScreenAsk.app"
