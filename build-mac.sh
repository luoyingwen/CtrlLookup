#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PKG_DIR="$SCRIPT_DIR/macos"
DIST_DIR="$SCRIPT_DIR/dist"
APP_BUNDLE="$DIST_DIR/CtrlLookup.app"

echo "==> Running CtrlLookup macOS unit tests..."
swift run --package-path "$PKG_DIR" CtrlLookupTests

echo "==> Building CtrlLookupMac & CtrlLookupDictionarySetup (release)..."
swift build --package-path "$PKG_DIR" -c release

BIN_DIR="$(swift build --package-path "$PKG_DIR" -c release --show-bin-path)"

echo "==> Packaging $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BIN_DIR/CtrlLookupMac" "$APP_BUNDLE/Contents/MacOS/CtrlLookup"
cp "$BIN_DIR/CtrlLookupDictionarySetup" "$APP_BUNDLE/Contents/MacOS/CtrlLookupDictionarySetup"
chmod +x "$APP_BUNDLE/Contents/MacOS/CtrlLookup" "$APP_BUNDLE/Contents/MacOS/CtrlLookupDictionarySetup"

cat > "$APP_BUNDLE/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>CtrlLookup</string>
    <key>CFBundleExecutable</key>
    <string>CtrlLookup</string>
    <key>CFBundleIdentifier</key>
    <string>com.luoyingwen.CtrlLookup</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>CtrlLookup</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

SIGN_ID="${CODESIGN_IDENTITY:--}"
codesign --force --deep --sign "$SIGN_ID" "$APP_BUNDLE"

echo "==> Running CtrlLookup.app self-test..."
"$APP_BUNDLE/Contents/MacOS/CtrlLookup" --self-test

echo "==> Build & verification succeeded: $APP_BUNDLE"
