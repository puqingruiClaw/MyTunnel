#!/usr/bin/env bash
# scripts/make-dmg.sh
#
# Package dist/rust/MyTunnel.app as dist/rust/MyTunnel-<version>.dmg for distribution.
#
# Packaging notes:
# - The script uses hdiutil and ditto, which ship with macOS.
#   A fresh clone can build a DMG without installing create-dmg,
#   and recipients can open the image with the system tools.
# - make-app.sh signs the app, using an ad-hoc signature by default.
#   The disk image preserves that signature. hdiutil verifies the image.
#   The packaging process does not submit the app for Apple notarization.
#   Set CODESIGN_ID for make-app.sh to choose a signing identity.
# - The image contains MyTunnel.app and an Applications symlink.
#   Drag the app to Applications to install it.
#
# Usage:
#   scripts/make-dmg.sh              # Run make-app.sh, then build the image
#   scripts/make-dmg.sh --no-build   # Package the existing dist/rust/MyTunnel.app
#   scripts/make-dmg.sh --open       # Open the finished image
#
# Environment:
#   APP_VERSION   Version (default: read from dist/rust/MyTunnel.app/Contents/Info.plist)
#   DMG_NAME      Volume name (default: "MyTunnel Installer")

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# --- Constants ---
APP_NAME="MyTunnel"
DIST_DIR="dist/rust"
APP_PATH="${DIST_DIR}/${APP_NAME}.app"
DMG_VOLNAME="${DMG_NAME:-MyTunnel Installer}"

# --- Arguments ---
DO_BUILD=1
DO_OPEN=0
for arg in "$@"; do
  case "$arg" in
    --no-build) DO_BUILD=0 ;;
    --open)     DO_OPEN=1 ;;
    -h|--help)  sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "❌ Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

# --- 1. Ensure the app bundle exists ---
if [[ "$DO_BUILD" == "1" ]]; then
  echo "▶ Building $APP_PATH with make-app.sh"
  ./scripts/make-app.sh
fi

if [[ ! -d "$APP_PATH" ]]; then
  echo "❌ Cannot find $APP_PATH. Run make-app.sh first." >&2
  exit 1
fi

# --- 2. Read the version ---
if [[ -z "${APP_VERSION:-}" ]]; then
  APP_VERSION="$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" \
    "${APP_PATH}/Contents/Info.plist" 2>/dev/null || echo "0.0.0-dev")"
fi
DMG_FINAL="${DIST_DIR}/${APP_NAME}-${APP_VERSION}.dmg"

echo "▶ DMG packager"
echo "   app path      : $APP_PATH"
echo "   version       : $APP_VERSION"
echo "   volume name   : $DMG_VOLNAME"
echo "   output        : $DMG_FINAL"
echo

# Assemble and verify in a temporary directory before replacing the artifact.
STAGE_DIR="$(mktemp -d -t mytunnel-dmg)"
trap 'rm -rf "$STAGE_DIR"' EXIT
mkdir "$STAGE_DIR/content"
ditto "$APP_PATH" "$STAGE_DIR/content/$APP_NAME.app"
ln -s /Applications "$STAGE_DIR/content/Applications"
hdiutil create -srcfolder "$STAGE_DIR/content" -volname "$DMG_VOLNAME" \
    -fs HFS+ -format UDZO "$STAGE_DIR/package.dmg"
hdiutil verify "$STAGE_DIR/package.dmg"
mv "$STAGE_DIR/package.dmg" "$DMG_FINAL"

DMG_SIZE="$(du -h "$DMG_FINAL" | awk '{print $1}')"
echo
echo "✅ Packaged $DMG_FINAL ($DMG_SIZE)"
echo
echo "Installation instructions to include with the DMG:"
echo "────────────────────────────────────────────────────"
echo "1. Double-click MyTunnel-${APP_VERSION}.dmg to mount it."
echo "2. Drag MyTunnel to Applications."
echo "3. If Gatekeeper blocks the first launch, open Applications in Finder,"
echo "   right-click MyTunnel.app, choose Open, and confirm Open in the dialog."
echo "   After the first approval, double-click the app to open it normally."
echo "4. Requires an Apple Silicon Mac with macOS 14 Sonoma or later."
echo "────────────────────────────────────────────────────"

if [[ "$DO_OPEN" == "1" ]]; then
  echo
  echo "▶ open $DMG_FINAL"
  open "$DMG_FINAL"
fi
