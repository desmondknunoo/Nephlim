#!/usr/bin/env bash
# Builds NephlimSwift.app (dev identity) around the SwiftPM binary.
# The bundle is required for microphone/speech: macOS TCC-aborts any
# process that requests those without usage-description keys in Info.plist.
set -euo pipefail
cd "$(dirname "$0")"

swift build
BIN="$(swift build --show-bin-path)/NephlimApp"
APP="NephlimSwift.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/NephlimApp"
chmod +x "$APP/Contents/MacOS/NephlimApp"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDisplayName</key>
	<string>Nephlim</string>
	<key>CFBundleExecutable</key>
	<string>NephlimApp</string>
	<key>CFBundleIdentifier</key>
	<string>com.nephlim.dev</string>
	<key>CFBundleName</key>
	<string>Nephlim</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>0.1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSPrincipalClass</key>
	<string>NSApplication</string>
	<key>NSMicrophoneUsageDescription</key>
	<string>Nephlim uses the microphone only for push-to-talk dictation that you start yourself, transcribed on-device into a question.</string>
	<key>NSSpeechRecognitionUsageDescription</key>
	<string>Nephlim uses on-device speech recognition to transcribe your dictation into a question. Audio is not sent to OpenRouter; only the resulting text prompt is, when you press Send.</string>
</dict>
</plist>
PLIST

if [ -d Notices ]; then
	cp -R Notices "$APP/Contents/Resources/Notices"
fi

if [ -x dist/worker/worker ]; then
	cp -R dist/worker "$APP/Contents/Resources/worker"
	echo "Bundled dist/worker -> Contents/Resources/worker"
else
	echo "Note: dist/worker not built, so the app will use the dev .venv worker when launched from the project root. Run 'bash bundle-worker.sh' first for a standalone bundle."
fi

codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "Built $APP"
echo "Run it with: open $APP"
