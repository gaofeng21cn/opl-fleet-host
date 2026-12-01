#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
APP_NAME="Gemini Companion"
OUT_APP="$REPO_DIR/dist/${APP_NAME}.app"
MACOS_DIR="$OUT_APP/Contents/MacOS"
SRC_FILE="$REPO_DIR/menubar/OPLBridgeMenu.swift"

rm -rf "$REPO_DIR/dist/OPL Bridge Menu.app"
mkdir -p "$MACOS_DIR"

/usr/bin/swiftc \
  -O \
  -framework AppKit \
  -framework Foundation \
  "$SRC_FILE" \
  -o "$MACOS_DIR/GeminiCompanion"

cat > "$OUT_APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh_CN</string>
  <key>CFBundleDisplayName</key>
  <string>OPL Gemini Companion</string>
  <key>CFBundleExecutable</key>
  <string>GeminiCompanion</string>
  <key>CFBundleIdentifier</key>
  <string>com.opl.gemini-companion.menu</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>0.2.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>13.0</string>
  <key>LSUIElement</key>
  <true/>
</dict>
</plist>
EOF

echo "[opl-gemini-companion] Built: $OUT_APP"

if [ "${1:-}" = "--install" ]; then
  TARGET="/Applications/${APP_NAME}.app"
  rm -rf "$TARGET"
  cp -R "$OUT_APP" "$TARGET"
  echo "[opl-gemini-companion] Installed: $TARGET"
fi
