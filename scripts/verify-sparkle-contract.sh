#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
INFO_PLIST="$ROOT_DIR/Resources/Info.plist"
EXPECTED_FEED_URL="https://github.com/gaofeng21cn/opl-fleet-host/releases/latest/download/appcast.xml"

# 1. Package.swift must wire Sparkle 2 into GeminiCompanion with Frameworks rpath.
grep -Fq 'https://github.com/sparkle-project/Sparkle' "$ROOT_DIR/Package.swift"
grep -Fq '.product(name: "Sparkle", package: "Sparkle")' "$ROOT_DIR/Package.swift"
grep -Fq '@executable_path/../Frameworks' "$ROOT_DIR/Package.swift"

# 2. Info.plist and version manifests must stay aligned and satisfy Sparkle defaults.
plutil -lint "$INFO_PLIST" >/dev/null
ACTUAL_FEED_URL="$(plutil -extract SUFeedURL raw "$INFO_PLIST")"
ACTUAL_PUBLIC_KEY="$(plutil -extract SUPublicEDKey raw "$INFO_PLIST")"
ACTUAL_AUTO_CHECKS="$(plutil -extract SUEnableAutomaticChecks raw "$INFO_PLIST")"
ACTUAL_AUTO_UPDATE="$(plutil -extract SUAutomaticallyUpdate raw "$INFO_PLIST")"
ACTUAL_INTERVAL="$(plutil -extract SUScheduledCheckInterval raw "$INFO_PLIST")"
ACTUAL_VERSION="$(plutil -extract CFBundleShortVersionString raw "$INFO_PLIST")"
ACTUAL_BUILD="$(plutil -extract CFBundleVersion raw "$INFO_PLIST")"

if [[ "$ACTUAL_FEED_URL" != "$EXPECTED_FEED_URL" ]]; then
  echo "Unexpected SUFeedURL in Info.plist: ${ACTUAL_FEED_URL:-none}" >&2
  exit 1
fi
if [[ "$ACTUAL_AUTO_CHECKS" != "true" ]]; then
  echo "Expected SUEnableAutomaticChecks=true, got ${ACTUAL_AUTO_CHECKS:-none}" >&2
  exit 1
fi
if [[ "$ACTUAL_AUTO_UPDATE" != "false" ]]; then
  echo "Expected SUAutomaticallyUpdate=false, got ${ACTUAL_AUTO_UPDATE:-none}" >&2
  exit 1
fi
if [[ "$ACTUAL_INTERVAL" != "21600" ]]; then
  echo "Expected SUScheduledCheckInterval=21600, got ${ACTUAL_INTERVAL:-none}" >&2
  exit 1
fi

python3 - "$ROOT_DIR" "$ACTUAL_VERSION" "$ACTUAL_BUILD" "$ACTUAL_PUBLIC_KEY" <<'PY'
import base64
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
plist_ver, plist_build, pub_key = sys.argv[2:5]

raw_pub = base64.b64decode(pub_key, validate=True)
if len(raw_pub) != 32:
    raise SystemExit(f"Expected 32-byte Ed25519 public key, got {len(raw_pub)} bytes")

pv = json.loads((root / "product-version.json").read_text(encoding="utf-8"))["version"]
pkg = json.loads((root / "package.json").read_text(encoding="utf-8"))["version"]
if pv != plist_ver or pkg != plist_ver:
    raise SystemExit(f"Version mismatch: product-version={pv}, package={pkg}, Info.plist={plist_ver}")

parts = plist_ver.split(".")
if len(parts) != 3:
    raise SystemExit(f"Expected X.Y.Z version, got {plist_ver}")
expected_build = str(int(parts[0]) * 10000 + int(parts[1]) * 100 + int(parts[2]))
if plist_build != expected_build:
    raise SystemExit(f"Expected CFBundleVersion={expected_build}, got {plist_build}")
PY

# 3. Menu bar app must expose native Sparkle in-app update controls (not CLI upgrade hints).
if grep -Fq 'brew upgrade --cask' "$ROOT_DIR/Sources/GeminiCompanion/MenuBarApp.swift"; then
  echo "MenuBarApp.swift must not replace in-app updates with CLI upgrade hints." >&2
  exit 1
fi
grep -Fq 'OPLMacMenuBarKit' "$ROOT_DIR/Sources/GeminiCompanion/AppUpdater.swift"
grep -Fq 'OPLAppUpdater' "$ROOT_DIR/Sources/GeminiCompanion/AppUpdater.swift"
grep -Fq 'opl-menubar-kit' "$ROOT_DIR/Package.swift"
grep -Fq 'checkForUpdates()' "$ROOT_DIR/Sources/GeminiCompanion/MenuBarApp.swift"

# 4. Release workflow and manifest must invoke reusable macOS Sparkle release workflow and appcast.xml.
grep -Fq 'gaofeng21cn/opl-release/.github/workflows/reusable-macos-sparkle-release.yml@v1' \
  "$ROOT_DIR/.github/workflows/release.yml"
grep -Fq 'appcast.xml' "$ROOT_DIR/.github/workflows/release.yml"
grep -Fq '"opl-fleet-host"' "$ROOT_DIR/.opl-release.json"

# 5. Optional built .app bundle deep inspection.
if [[ $# -ge 1 && -d "$1" ]]; then
  APP_BUNDLE="$1"
  PLIST="$APP_BUNDLE/Contents/Info.plist"
  plutil -lint "$PLIST" >/dev/null
  test "$(plutil -extract CFBundleShortVersionString raw "$PLIST")" = "$ACTUAL_VERSION"
  test "$(plutil -extract CFBundleVersion raw "$PLIST")" = "$ACTUAL_BUILD"
  test "$(plutil -extract SUFeedURL raw "$PLIST")" = "$EXPECTED_FEED_URL"
  test "$(plutil -extract SUEnableAutomaticChecks raw "$PLIST")" = "true"
  test "$(plutil -extract SUAutomaticallyUpdate raw "$PLIST")" = "false"

  for companion_file in \
    "$APP_BUNDLE/Contents/Resources/companion/src/agent-daemon.ts" \
    "$APP_BUNDLE/Contents/Resources/companion/bin/agent-runner-mcp.sh" \
    "$APP_BUNDLE/Contents/Resources/companion/bin/desktop-mcp.sh"
  do
    test -f "$companion_file"
  done
  test -x "$APP_BUNDLE/Contents/Resources/companion/bin/agent-runner-mcp.sh"
  test -x "$APP_BUNDLE/Contents/Resources/companion/bin/desktop-mcp.sh"

  SPARKLE_FW="$APP_BUNDLE/Contents/Frameworks/Sparkle.framework"
  test -d "$SPARKLE_FW"
  test -f "$SPARKLE_FW/Versions/B/Sparkle"
  for comp in \
    "$SPARKLE_FW/Versions/B/XPCServices/Installer.xpc" \
    "$SPARKLE_FW/Versions/B/XPCServices/Downloader.xpc" \
    "$SPARKLE_FW/Versions/B/Autoupdate" \
    "$SPARKLE_FW/Versions/B/Updater.app" \
    "$SPARKLE_FW"
  do
    codesign --verify --strict "$comp"
  done
  codesign --verify --deep --strict "$APP_BUNDLE"
  if [[ -n "${OPL_EXPECTED_TEAM_ID:-}" ]]; then
    SIGNATURE_DETAILS="$(codesign -dv --verbose=4 "$APP_BUNDLE" 2>&1)"
    test "$(sed -n 's/^TeamIdentifier=//p' <<<"$SIGNATURE_DETAILS")" = "$OPL_EXPECTED_TEAM_ID"
  fi
fi

echo "Verified OPL Fleet Host Sparkle 2 contract and self-contained bundle (v$ACTUAL_VERSION, build $ACTUAL_BUILD)."
