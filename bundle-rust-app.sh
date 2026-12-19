#!/usr/bin/env bash
# Builds Nephlim.app (Rust/egui) with the native planner.
# Separate bundle id/name from the Swift build so both can be installed.
set -euo pipefail
cd "$(dirname "$0")"

mkdir -p rust-app/target/voice
swiftc -O -module-cache-path "$PWD/rust-app/target/voice/cache" -emit-library rust-app/Dictation.swift rust-app/DesktopControl.swift -o rust-app/target/voice/libDictation.dylib -Xlinker -install_name -Xlinker @executable_path/../Frameworks/libDictation.dylib
cargo rustc --locked --release --manifest-path rust-app/Cargo.toml --features mac-dictation -- -L "native=$PWD/rust-app/target/voice" -l dylib=Dictation
BIN="rust-app/target/release/nephlim"
APP="Nephlim.app"

if [ -e "$APP" ]; then mv "$APP" "rust-app/target/Nephlim-$(date +%s).app"; fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mkdir -p "$APP/Contents/Frameworks"
cp rust-app/target/voice/libDictation.dylib "$APP/Contents/Frameworks/"
codesign --force --sign - "$APP/Contents/Frameworks/libDictation.dylib"
cp "$BIN" "$APP/Contents/MacOS/Nephlim"
chmod +x "$APP/Contents/MacOS/Nephlim"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDisplayName</key>
	<string>Nephlim</string>
	<key>CFBundleExecutable</key>
	<string>Nephlim</string>
	<key>CFBundleIdentifier</key>
	<string>com.nephlim.desktop</string>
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
    <string>Listen on this Mac for spoken commands when you tap the microphone or enable Hey Nephlim.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Recognize commands on this Mac. Questions are sent to OpenRouter as text.</string>
</dict>
</plist>
PLIST

if [ -d Notices ]; then
	cp -R Notices "$APP/Contents/Resources/Notices"
fi

codesign --force --deep --sign - "$APP"
codesign --verify --deep --strict "$APP"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "Built $APP"
echo "Run it with: open $APP"
echo "DMG: hdiutil create -volname Nephlim -srcfolder $APP -ov -format UDZO Nephlim.dmg"
