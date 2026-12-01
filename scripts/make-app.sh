#!/usr/bin/env bash
# scripts/make-app.sh
#
# Package Cargo's mytunnel executable as a standard macOS app at
# dist/rust/MyTunnel.app. Local builds use an ad-hoc signature by default.
# Set CODESIGN_ID to sign with another identity.
# To build a disk image from the bundle, run scripts/make-dmg.sh --no-build.
#
# Usage:
#   scripts/make-app.sh             # Build, bundle, and sign
#   scripts/make-app.sh --no-build  # Reuse an existing release build
#   scripts/make-app.sh --open      # Open the app after packaging
#   scripts/make-app.sh --clean     # Clear the Rust packaging output first
#
# Environment:
#   BUNDLE_ID     CFBundleIdentifier (default: com.mytunnel.app)
#   APP_VERSION   CFBundleShortVersionString (default: Cargo package version)
#   BUILD_NUMBER  CFBundleVersion (default: Git commit count)
#   CODESIGN_ID   Signing identity (default: "-" for ad-hoc signing)

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# --- Constants ---
APP_NAME="MyTunnel"
EXECUTABLE_NAME="MyTunnel"
DEFAULT_BUNDLE_ID="com.mytunnel.app"
DIST_DIR="dist/rust"
APP_DIR="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RES_DIR="${CONTENTS_DIR}/Resources"

# --- Arguments ---
DO_BUILD=1
DO_OPEN=0
DO_CLEAN=0
for arg in "$@"; do
  case "$arg" in
    --no-build) DO_BUILD=0 ;;
    --open)     DO_OPEN=1 ;;
    --clean)    DO_CLEAN=1 ;;
    -h|--help)
      sed -n '2,20p' "$0"
      exit 0
      ;;
    *) echo "❌ Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

# --- Version information ---
BUNDLE_ID="${BUNDLE_ID:-$DEFAULT_BUNDLE_ID}"
if [[ -z "${APP_VERSION:-}" ]]; then
  APP_VERSION="$(awk -F '"' '/^version = "/ {print $2; exit}' Cargo.toml)"
fi
if [[ -z "${BUILD_NUMBER:-}" ]]; then
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
  else
    BUILD_NUMBER="1"
  fi
fi
CODESIGN_ID="${CODESIGN_ID:--}"  # A dash selects ad-hoc signing.

echo "▶ MyTunnel packager"
echo "   bundle id     : $BUNDLE_ID"
echo "   version       : $APP_VERSION"
echo "   build number  : $BUILD_NUMBER"
echo "   codesign id   : $CODESIGN_ID $([[ "$CODESIGN_ID" == "-" ]] && echo "(ad-hoc)" )"
echo

# --- 1. build ---
if [[ "$DO_BUILD" == "1" ]]; then
  echo "▶ cargo build --release --locked"
  MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}" cargo build --release --locked
fi

BIN_PATH="$(cargo metadata --offline --no-deps --format-version 1 | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')/release"
SRC_EXEC="${BIN_PATH}/mytunnel"
if [[ ! -x "$SRC_EXEC" ]]; then
  echo "Rust executable not found: $SRC_EXEC" >&2
  exit 1
fi

# Generate all icon sizes before replacing the app in case conversion fails.
ICON_SOURCE="assets/AppIcon.png"
if [[ ! -f "$ICON_SOURCE" ]]; then
  echo "Application icon not found: $ICON_SOURCE" >&2
  exit 1
fi
ICON_STAGE="$(mktemp -d -t mytunnel-icon)"
trap 'rm -rf "$ICON_STAGE"' EXIT
ICONSET="$ICON_STAGE/AppIcon.iconset"
mkdir "$ICONSET"
for size in 16 32 128 256 512; do
  sips -Z "$size" "$ICON_SOURCE" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -Z "$((size * 2))" "$ICON_SOURCE" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$ICON_STAGE/AppIcon.icns"

# --- 2. clean ---
if [[ "$DO_CLEAN" == "1" ]]; then
  echo "▶ rm -rf $DIST_DIR"
  rm -rf "$DIST_DIR"
fi

echo "▶ Assembling the .app bundle"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

# --- 3. Copy the executable ---
cp "$SRC_EXEC" "${MACOS_DIR}/${EXECUTABLE_NAME}"
chmod +x "${MACOS_DIR}/${EXECUTABLE_NAME}"

# --- 4. Write Info.plist ---
# Bundle metadata:
# - CFBundleIdentifier identifies the app and its notifications to macOS.
# - LSMinimumSystemVersion matches the Rust release deployment target of 14.0.
# - LSUIElement=false keeps the Dock icon. AppKit's NSStatusItem supplies the menu bar item.
# - NSHumanReadableCopyright contains the placeholder copyright notice.
# - NSUserNotificationsUsageDescription explains why the app requests notification access.
cat > "${CONTENTS_DIR}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>zh-Hans</string>
    </array>
    <key>CFBundleDisplayName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleName</key>
    <string>${APP_NAME}</string>
    <key>CFBundleExecutable</key>
    <string>${EXECUTABLE_NAME}</string>
    <key>CFBundleIdentifier</key>
    <string>${BUNDLE_ID}</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>CFBundleSignature</key>
    <string>????</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <false/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>© 2026 MyTunnel. All rights reserved.</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
    <key>NSUserNotificationsUsageDescription</key>
    <string>MyTunnel uses notifications to inform you when a tunnel connects, fails, or reconnects.</string>
</dict>
</plist>
PLIST

# --- 5. Install the app icon ---
cp "$ICON_STAGE/AppIcon.icns" "${RES_DIR}/AppIcon.icns"
for locale in en zh-Hans; do
  mkdir -p "$RES_DIR/$locale.lproj"
  cp "assets/$locale.lproj/InfoPlist.strings" "$RES_DIR/$locale.lproj/"
done

# --- 6. Sign with the selected identity or an ad-hoc signature ---
echo "▶ codesign"
codesign --force --sign "$CODESIGN_ID" \
  --options runtime \
  --timestamp=none \
  "$APP_DIR"

# --- 7. Verify the bundle ---
echo "▶ Verifying the bundle"
codesign --verify --deep --strict --verbose=1 "$APP_DIR" 2>&1 | sed 's/^/   /'
plutil -lint "${CONTENTS_DIR}/Info.plist" > /dev/null
echo "   Info.plist OK"

APP_SIZE="$(du -sh "$APP_DIR" | awk '{print $1}')"
echo
echo "✅ Packaged $APP_DIR ($APP_SIZE)"
echo "   Open the app: open $APP_DIR"
echo "   Run from the command line: $APP_DIR/Contents/MacOS/$EXECUTABLE_NAME"

if [[ "$DO_OPEN" == "1" ]]; then
  echo
  echo "▶ open $APP_DIR"
  open "$APP_DIR"
fi
