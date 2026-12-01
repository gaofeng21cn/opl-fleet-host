#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
APP_NAME="Gemini Companion"
OUT_APP="$REPO_DIR/dist/${APP_NAME}.app"
MACOS_DIR="$OUT_APP/Contents/MacOS"
RES_DIR="$OUT_APP/Contents/Resources"
SRC_FILE="$REPO_DIR/menubar/OPLBridgeMenu.swift"
ICON_RENDERER="$REPO_DIR/menubar/render-icon.swift"
CUSTOM_ICON=""
if [ -f "$REPO_DIR/assets/icon.png" ]; then
  CUSTOM_ICON="$REPO_DIR/assets/icon.png"
elif [ -f "$REPO_DIR/assets/icon.jpg" ]; then
  CUSTOM_ICON="$REPO_DIR/assets/icon.jpg"
fi

rm -rf "$REPO_DIR/dist/OPL Bridge Menu.app"
mkdir -p "$MACOS_DIR" "$RES_DIR"

/usr/bin/swiftc \
  -O \
  -framework AppKit \
  -framework Foundation \
  -framework ServiceManagement \
  "$SRC_FILE" \
  -o "$MACOS_DIR/GeminiCompanion"

# Build macOS .icns app icon directly (uses assets/icon.{png,jpg} if provided, otherwise renders OPL emblem)
RENDERER_BIN="$REPO_DIR/dist/.render-icon-$$"
/usr/bin/swiftc -O -framework AppKit -framework Foundation "$ICON_RENDERER" -o "$RENDERER_BIN"
"$RENDERER_BIN" "$RES_DIR/AppIcon.icns" "$CUSTOM_ICON"
rm -f "$RENDERER_BIN"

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
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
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
  <key>OPLCompanionRepoDir</key>
  <string>${REPO_DIR}</string>
  <key>NSDesktopFolderUsageDescription</key>
  <string>OPL Gemini Companion 需要访问桌面目录以代表本地编码助手执行授权任务。</string>
  <key>NSDocumentsFolderUsageDescription</key>
  <string>OPL Gemini Companion 需要访问文稿目录以代表本地编码助手执行授权任务。</string>
  <key>NSDownloadsFolderUsageDescription</key>
  <string>OPL Gemini Companion 需要访问下载目录以代表本地编码助手执行授权任务。</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>OPL Gemini Companion 需要自动化权限以协助检查状态和启动本地工具。</string>
</dict>
</plist>
EOF

/usr/bin/codesign --force --deep --sign - "$OUT_APP" >/dev/null 2>&1 || true

echo "[opl-gemini-companion] Built: $OUT_APP"

if [ "${1:-}" = "--install" ]; then
  TARGET="/Applications/${APP_NAME}.app"
  rm -rf "$TARGET"
  cp -R "$OUT_APP" "$TARGET"
  echo "[opl-gemini-companion] Installed: $TARGET"
fi
