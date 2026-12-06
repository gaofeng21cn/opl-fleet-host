#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
CONFIGURATION="release"
APP_NAME="OPL Fleet Host.app"
OUTPUT_PATH="$ROOT_DIR/dist/$APP_NAME"
SIGNING_IDENTITY="${OPL_SIGNING_IDENTITY:--}"
EXPLICIT_IDENTITY=0
if [[ -n "${OPL_SIGNING_IDENTITY:-}" ]]; then
  EXPLICIT_IDENTITY=1
fi
EXPECTED_TEAM_ID="${OPL_EXPECTED_TEAM_ID:-}"
REQUIRE_DEVELOPER_ID="${OPL_REQUIRE_DEVELOPER_ID:-0}"
VERSION="$(/usr/bin/plutil -extract version raw -o - "$ROOT_DIR/product-version.json")"
BUILD_NUMBER=""
EXPLICIT_BUILD_NUMBER=0
UNIVERSAL=0
INSTALL_APP=0
EXPECTED_FEED_URL="https://github.com/gaofeng21cn/opl-fleet-host/releases/latest/download/appcast.xml"

compute_monotonic_build_number() {
  local ver="$1"
  if [[ "$ver" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
    local major="${match[1]}"
    local minor="${match[2]}"
    local patch="${match[3]}"
    echo "$((10#$major * 10000 + 10#$minor * 100 + 10#$patch))"
  else
    echo "Version must follow X.Y.Z, got: $ver" >&2
    exit 2
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --configuration)
      CONFIGURATION="$2"
      shift 2
      ;;
    --output)
      OUTPUT_PATH="$2"
      shift 2
      ;;
    --identity)
      SIGNING_IDENTITY="$2"
      EXPLICIT_IDENTITY=1
      shift 2
      ;;
    --version)
      VERSION="$2"
      shift 2
      ;;
    --build-number)
      BUILD_NUMBER="$2"
      EXPLICIT_BUILD_NUMBER=1
      shift 2
      ;;
    --universal)
      UNIVERSAL=1
      shift
      ;;
    --install)
      INSTALL_APP=1
      shift
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

if [[ "$REQUIRE_DEVELOPER_ID" == "1" && "$SIGNING_IDENTITY" == "-" ]]; then
  echo "Developer ID signing is required for this build." >&2
  exit 1
fi

if (( ! EXPLICIT_IDENTITY )) && [[ "$SIGNING_IDENTITY" == "-" ]]; then
  DEV_ID_MATCHES="$(/usr/bin/security find-identity -v -p codesigning 2>/dev/null | /usr/bin/sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' || true)"
  DEV_ID_COUNT="$(/usr/bin/printf '%s\n' "$DEV_ID_MATCHES" | /usr/bin/grep -c 'Developer ID Application:' || true)"
  if [[ "$DEV_ID_COUNT" == "1" ]]; then
    SIGNING_IDENTITY="$(/usr/bin/printf '%s\n' "$DEV_ID_MATCHES" | /usr/bin/head -n 1)"
  fi
fi
echo "[opl-fleet-host] Signing identity: $SIGNING_IDENTITY"

if (( ! EXPLICIT_BUILD_NUMBER )); then
  BUILD_NUMBER="$(compute_monotonic_build_number "$VERSION")"
fi

cd "$ROOT_DIR"

ARCH_LIST=()
if (( UNIVERSAL )); then
  ARCH_LIST=(arm64 x86_64)
elif [[ -n "${OPL_GEMINI_COMPANION_ARCHS:-}" ]]; then
  ARCH_LIST=(${=OPL_GEMINI_COMPANION_ARCHS})
fi

BUILD_ARGS=(-c "$CONFIGURATION" --product GeminiCompanion)
for ARCH in "${ARCH_LIST[@]}"; do
  BUILD_ARGS+=(--arch "$ARCH")
done

swift build "${BUILD_ARGS[@]}"
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" --show-bin-path)"
BIN_PATH="$BIN_DIR/GeminiCompanion"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "Built binary not found: $BIN_PATH" >&2
  exit 1
fi

CONTENTS_DIR="$OUTPUT_PATH/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
RES_DIR="$CONTENTS_DIR/Resources"
COMPANION_DIR="$RES_DIR/companion"
PLIST_PATH="$CONTENTS_DIR/Info.plist"

rm -rf "$ROOT_DIR/dist/OPL Bridge Menu.app"
rm -rf "$OUTPUT_PATH"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$RES_DIR" "$COMPANION_DIR/src" "$COMPANION_DIR/bin" "$COMPANION_DIR/profiles"

ditto "$BIN_PATH" "$MACOS_DIR/GeminiCompanion"
chmod 755 "$MACOS_DIR/GeminiCompanion"

# Render macOS .icns app icon
CUSTOM_ICON=""
if [[ -f "$ROOT_DIR/assets/icon.png" ]]; then
  CUSTOM_ICON="$ROOT_DIR/assets/icon.png"
elif [[ -f "$ROOT_DIR/assets/icon.jpg" ]]; then
  CUSTOM_ICON="$ROOT_DIR/assets/icon.jpg"
fi

ICON_TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/opl-fleet-host-icon.XXXXXX")"
cleanup() {
  rm -rf "$ICON_TMP_DIR"
}
trap cleanup EXIT INT TERM

RENDERER_BIN="$ICON_TMP_DIR/render-icon"
/usr/bin/swiftc -O -framework AppKit -framework Foundation "$ROOT_DIR/menubar/render-icon.swift" -o "$RENDERER_BIN"
"$RENDERER_BIN" "$RES_DIR/AppIcon.icns" "$CUSTOM_ICON"

# Stage self-contained runtime payload (zero external npm dependencies)
for ts_file in "$ROOT_DIR"/src/*.ts; do
  ditto "$ts_file" "$COMPANION_DIR/src/${ts_file:t}"
done
for bin_name in agent-daemon.sh agent-runner-mcp.sh remote-compute-mcp.sh desktop-mcp.sh fleet-mcp.sh lib-node.sh doctor.ts mcp-setup.ts codex-thread-sync.ts; do
  ditto "$ROOT_DIR/bin/$bin_name" "$COMPANION_DIR/bin/$bin_name"
done
chmod 755 "$COMPANION_DIR/bin"/*.sh "$COMPANION_DIR/bin"/*.ts
for profile_file in "$ROOT_DIR"/profiles/*.md; do
  ditto "$profile_file" "$COMPANION_DIR/profiles/${profile_file:t}"
done
ditto "$ROOT_DIR/package.json" "$COMPANION_DIR/package.json"
ditto "$ROOT_DIR/LICENSE" "$COMPANION_DIR/LICENSE"

# Populate Info.plist
ditto "$ROOT_DIR/Resources/Info.plist" "$PLIST_PATH"
/usr/bin/plutil -replace CFBundleShortVersionString -string "$VERSION" "$PLIST_PATH"
/usr/bin/plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$PLIST_PATH"
/usr/bin/plutil -lint "$PLIST_PATH" >/dev/null

/usr/bin/xattr -cr "$OUTPUT_PATH"

ARCHS_STR="${ARCH_LIST[*]}"
SHARED_EMBED_SCRIPT="${OPL_MACOS_SPARKLE_SCRIPTS_DIR:-}/embed-and-sign-sparkle.sh"
if [[ -n "${OPL_MACOS_SPARKLE_SCRIPTS_DIR:-}" && -x "$SHARED_EMBED_SCRIPT" ]]; then
  EMBED_ARGS=(
    --app "$OUTPUT_PATH"
    --signing-identity "$SIGNING_IDENTITY"
    --artifacts-dir "$ROOT_DIR/.build/artifacts"
    --expected-feed-url "$EXPECTED_FEED_URL"
  )
  if [[ -n "$ARCHS_STR" ]]; then
    EMBED_ARGS+=(--archs "$ARCHS_STR")
  fi
  "$SHARED_EMBED_SCRIPT" "${EMBED_ARGS[@]}"
else
  SPARKLE_FRAMEWORK_SRC="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
  if [[ ! -d "$SPARKLE_FRAMEWORK_SRC" ]]; then
    SPARKLE_FRAMEWORK_SRC="$(find "$ROOT_DIR/.build/artifacts" -path '*/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework' -type d -print -quit 2>/dev/null || true)"
  fi
  if [[ -z "$SPARKLE_FRAMEWORK_SRC" || ! -d "$SPARKLE_FRAMEWORK_SRC" ]]; then
    echo "Sparkle.framework not found under $ROOT_DIR/.build/artifacts. Run swift package resolve first." >&2
    exit 1
  fi
  SPARKLE_DEST="$FRAMEWORKS_DIR/Sparkle.framework"
  SPARKLE_VER="$SPARKLE_DEST/Versions/B"
  ditto "$SPARKLE_FRAMEWORK_SRC" "$SPARKLE_DEST"
  for ARCH in "${ARCH_LIST[@]}"; do
    /usr/bin/lipo "$SPARKLE_VER/Sparkle" -verify_arch "$ARCH"
  done
  SPARKLE_SIGN_ARGS=(--force --sign "$SIGNING_IDENTITY")
  if [[ "$SIGNING_IDENTITY" != "-" ]]; then
    SPARKLE_SIGN_ARGS+=(--options runtime --timestamp)
  fi
  /usr/bin/codesign "${SPARKLE_SIGN_ARGS[@]}" "$SPARKLE_VER/XPCServices/Installer.xpc"
  /usr/bin/codesign "${SPARKLE_SIGN_ARGS[@]}" --preserve-metadata=entitlements "$SPARKLE_VER/XPCServices/Downloader.xpc"
  /usr/bin/codesign "${SPARKLE_SIGN_ARGS[@]}" "$SPARKLE_VER/Autoupdate"
  /usr/bin/codesign "${SPARKLE_SIGN_ARGS[@]}" "$SPARKLE_VER/Updater.app"
  /usr/bin/codesign "${SPARKLE_SIGN_ARGS[@]}" "$SPARKLE_DEST"
fi

for ARCH in "${ARCH_LIST[@]}"; do
  /usr/bin/lipo "$MACOS_DIR/GeminiCompanion" -verify_arch "$ARCH"
done

APP_SIGN_ARGS=(--force --sign "$SIGNING_IDENTITY")
if [[ "$SIGNING_IDENTITY" != "-" ]]; then
  APP_SIGN_ARGS+=(--options runtime --timestamp)
fi
/usr/bin/codesign "${APP_SIGN_ARGS[@]}" "$OUTPUT_PATH"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$OUTPUT_PATH"

if [[ "$SIGNING_IDENTITY" != "-" ]]; then
  SIGNATURE_DETAILS="$(/usr/bin/codesign -dv --verbose=4 "$OUTPUT_PATH" 2>&1)"
  ACTUAL_TEAM_ID="$(sed -n 's/^TeamIdentifier=//p' <<<"$SIGNATURE_DETAILS")"
  grep -q '^Authority=Developer ID Application:' <<<"$SIGNATURE_DETAILS"
  grep -q 'flags=.*runtime' <<<"$SIGNATURE_DETAILS"
  grep -q '^Timestamp=' <<<"$SIGNATURE_DETAILS"
  if [[ -n "$EXPECTED_TEAM_ID" && "$ACTUAL_TEAM_ID" != "$EXPECTED_TEAM_ID" ]]; then
    echo "Expected Team ID $EXPECTED_TEAM_ID, got ${ACTUAL_TEAM_ID:-none}." >&2
    exit 1
  fi
fi

echo "[opl-fleet-host] Built: $OUTPUT_PATH (version=$VERSION build=$BUILD_NUMBER)"

if (( INSTALL_APP )); then
  TARGET="/Applications/$APP_NAME"
  STAGING="/Applications/.OPL Fleet Host.app.staging.$$"
  rm -rf "$STAGING"
  ditto "$OUTPUT_PATH" "$STAGING"
  rm -rf "$TARGET"
  mv "$STAGING" "$TARGET"
  echo "[opl-fleet-host] Installed: $TARGET"

  LOCAL_BIN_DIR="$HOME/.local/bin"
  mkdir -p "$LOCAL_BIN_DIR"
  ln -sfn "$TARGET/Contents/Resources/companion/bin/desktop-mcp.sh" "$LOCAL_BIN_DIR/opl-desktop-mcp"
  ln -sfn "$TARGET/Contents/Resources/companion/bin/agent-runner-mcp.sh" "$LOCAL_BIN_DIR/opl-agent-runner-mcp"
  ln -sfn "$TARGET/Contents/Resources/companion/bin/remote-compute-mcp.sh" "$LOCAL_BIN_DIR/opl-remote-compute-mcp"
  ln -sfn "$TARGET/Contents/Resources/companion/bin/fleet-mcp.sh" "$LOCAL_BIN_DIR/opl-fleet-mcp"
  echo "[opl-fleet-host] Linked space-free MCP commands in $LOCAL_BIN_DIR"
fi
