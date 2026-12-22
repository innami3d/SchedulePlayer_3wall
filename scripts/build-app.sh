#!/bin/bash
set -euo pipefail
PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$PROJECT_ROOT"
export CLANG_MODULE_CACHE_PATH="$PROJECT_ROOT/.build/module-cache"
BUILD_ARGS=(--disable-sandbox --configuration release --cache-path .build/cache --config-path .build/config --security-path .build/security)
swift build "${BUILD_ARGS[@]}" --product GeoBoxPlayer
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
APP_DIR="$PROJECT_ROOT/dist/Schedule Player Dev.app"
mkdir -p "$APP_DIR/Contents/MacOS"
mkdir -p "$APP_DIR/Contents/Resources"
cp "$PROJECT_ROOT/Resources/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
cp "$BIN_DIR/GeoBoxPlayer" "$APP_DIR/Contents/MacOS/GeoBoxPlayer"
cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>GeoBoxPlayer</string>
<key>CFBundleIdentifier</key><string>jp.namipi.SchedulePlayerDev</string>
<key>CFBundleName</key><string>Schedule Player Dev</string>
<key>CFBundleDisplayName</key><string>Schedule Player Dev</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1.0</string>
<key>CFBundleVersion</key><string>17</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSCameraUsageDescription</key><string>キャプチャーのプレビューと投影に選択したカメラの映像を使用します。</string>
<key>NSMicrophoneUsageDescription</key><string>キャプチャー映像と一緒にカメラの入力音声を送出します。</string>
<key>NSCameraUseContinuityCameraDeviceType</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
</dict></plist>
PLIST
plutil -lint "$APP_DIR/Contents/Info.plist"
codesign --force --sign - --identifier jp.namipi.SchedulePlayerDev "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"
touch "$APP_DIR"
ZIP_PATH="$PROJECT_ROOT/dist/Schedule Player Dev.zip"
ditto -c -k --norsrc --keepParent "$APP_DIR" "$ZIP_PATH"
unzip -tq "$ZIP_PATH"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$LSREGISTER" ]]; then
    "$LSREGISTER" -f "$APP_DIR"
fi
printf 'Built: %s\n' "$APP_DIR" "$ZIP_PATH"
