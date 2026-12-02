#!/bin/zsh
set -euo pipefail

ROOT_DIR="${0:A:h:h}"
INFO_PLIST="$ROOT_DIR/Resources/Info.plist"
EXPECTED_FEED_URL="https://github.com/gaofeng21cn/opl-gemini-companion/releases/latest/download/appcast.xml"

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
grep -Fq 'opl-mac-menubar-kit' "$ROOT_DIR/Package.swift"
grep -Fq 'checkForUpdates()' "$ROOT_DIR/Sources/GeminiCompanion/MenuBarApp.swift"

# 4. Release workflow and manifest must invoke reusable macOS Sparkle release workflow and appcast.xml.
grep -Fq 'gaofeng21cn/opl-release/.github/workflows/reusable-macos-sparkle-release.yml@v1' \
  "$ROOT_DIR/.github/workflows/release.yml"
grep -Fq 'appcast.xml' "$ROOT_DIR/.github/workflows/release.yml"
grep -Fq '"opl-gemini-companion"' "$ROOT_DIR/.opl-release.json"

# 5. End-to-end signed appcast generation and verification using an ephemeral Ed25519 key pair.
SPARKLE_BIN_DIR="$ROOT_DIR/.build/artifacts/sparkle/Sparkle/bin"
if [[ ! -x "$SPARKLE_BIN_DIR/generate_appcast" ]]; then
  FOUND_TOOL="$(find "$ROOT_DIR/.build/artifacts" -path '*/Sparkle/bin/generate_appcast' -type f -perm -u+x -print -quit 2>/dev/null || true)"
  if [[ -n "$FOUND_TOOL" ]]; then
    SPARKLE_BIN_DIR="${FOUND_TOOL:h}"
  fi
fi
GENERATE_APPCAST="$SPARKLE_BIN_DIR/generate_appcast"
SIGN_UPDATE="$SPARKLE_BIN_DIR/sign_update"
if [[ ! -x "$GENERATE_APPCAST" || ! -x "$SIGN_UPDATE" ]]; then
  echo "Sparkle CLI tools missing under .build/artifacts; run swift package resolve first." >&2
  exit 1
fi

TEMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/opl-gemini-sparkle-contract.XXXXXX")"
cleanup() {
  rm -rf "${TEMP_ROOT:?}"
}
trap cleanup EXIT INT TERM

EPHEMERAL_KEYS="$(swift -e 'import CryptoKit; import Foundation; let key = Curve25519.Signing.PrivateKey(); print(key.rawRepresentation.base64EncodedString()); print(key.publicKey.rawRepresentation.base64EncodedString())')"
EPHEMERAL_PRIV_KEY="$(printf '%s\n' "$EPHEMERAL_KEYS" | sed -n '1p')"
EPHEMERAL_PUB_KEY="$(printf '%s\n' "$EPHEMERAL_KEYS" | sed -n '2p')"

STAGING="$TEMP_ROOT/staging"
FAKE_APP="$STAGING/Gemini Companion.app"
mkdir -p "$FAKE_APP/Contents/MacOS"
cp "$INFO_PLIST" "$FAKE_APP/Contents/Info.plist"
plutil -replace SUPublicEDKey -string "$EPHEMERAL_PUB_KEY" "$FAKE_APP/Contents/Info.plist"
cp /usr/bin/true "$FAKE_APP/Contents/MacOS/GeminiCompanion"
chmod +x "$FAKE_APP/Contents/MacOS/GeminiCompanion"
codesign --force --sign - "$FAKE_APP" >/dev/null 2>&1

FAKE_DMG="$TEMP_ROOT/OPL-Gemini-Companion.dmg"
hdiutil create \
  -volname "Gemini Companion" \
  -srcfolder "$STAGING" \
  -format UDZO \
  -ov \
  "$FAKE_DMG" >/dev/null

APPCAST_WORK="$TEMP_ROOT/appcast-work"
mkdir -p "$APPCAST_WORK"
cp "$FAKE_DMG" "$APPCAST_WORK/OPL-Gemini-Companion.dmg"

printf '%s' "$EPHEMERAL_PRIV_KEY" | "$GENERATE_APPCAST" \
  --download-url-prefix "https://github.com/gaofeng21cn/opl-gemini-companion/releases/download/v$ACTUAL_VERSION/" \
  --ed-key-file - \
  "$APPCAST_WORK" >/dev/null

OUT_APPCAST="$APPCAST_WORK/appcast.xml"
[[ -s "$OUT_APPCAST" ]]
ED_SIGNATURE="$(
  python3 - "$OUT_APPCAST" "$ACTUAL_VERSION" "$ACTUAL_BUILD" <<'PY'
import sys
import xml.etree.ElementTree as ET

appcast_path, version, build = sys.argv[1:4]
sparkle_ns = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ns = {"sparkle": sparkle_ns}
root = ET.parse(appcast_path).getroot()
items = root.findall("./channel/item")
if len(items) != 1:
    raise SystemExit(f"Expected 1 appcast item, got {len(items)}")
item = items[0]
if item.findtext("sparkle:shortVersionString", namespaces=ns) != version:
    raise SystemExit("appcast shortVersionString mismatch")
if item.findtext("sparkle:version", namespaces=ns) != build:
    raise SystemExit("appcast version mismatch")
enc = item.find("enclosure")
if enc is None:
    raise SystemExit("appcast missing enclosure")
sig = enc.attrib.get(f"{{{sparkle_ns}}}edSignature", "")
if not sig:
    raise SystemExit("appcast missing sparkle:edSignature")
print(sig)
PY
)"

printf '%s' "$EPHEMERAL_PRIV_KEY" | "$SIGN_UPDATE" --ed-key-file - --verify "$FAKE_DMG" "$ED_SIGNATURE" >/dev/null

# Negative check: mismatched Ed25519 key must fail verification.
WRONG_PRIV_KEY="$(openssl rand -base64 32)"
if printf '%s' "$WRONG_PRIV_KEY" | "$SIGN_UPDATE" --ed-key-file - --verify "$FAKE_DMG" "$ED_SIGNATURE" >/dev/null 2>&1; then
  echo "sign_update unexpectedly verified signature with wrong private key." >&2
  exit 1
fi

# 6. Optional built .app bundle deep inspection.
if [[ $# -ge 1 && -d "$1" ]]; then
  APP_BUNDLE="$1"
  PLIST="$APP_BUNDLE/Contents/Info.plist"
  plutil -lint "$PLIST" >/dev/null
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
fi

echo "Verified Gemini Companion Sparkle 2 contract and self-contained bundle (v$ACTUAL_VERSION, build $ACTUAL_BUILD)."
