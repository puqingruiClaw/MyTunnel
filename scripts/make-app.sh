#!/usr/bin/env bash
# scripts/make-app.sh
#
# 把 Cargo 产出的 `mytunnel` 打包为标准 macOS
# `.app` bundle，产物落到 `dist/rust/MyTunnel.app`。默认走 ad-hoc 签名，
# 适合在本机运行和验证。可通过 CODESIGN_ID 指定其他签名身份。
# 生成的应用可用 scripts/make-dmg.sh --no-build 打成安装镜像。
#
# 用法：
#   scripts/make-app.sh           # 完整流程：build + bundle + adhoc sign
#   scripts/make-app.sh --no-build  # 跳过 cargo build（假设已有 release 产物）
#   scripts/make-app.sh --open      # 打包完成后 `open` 拉起应用
#   scripts/make-app.sh --clean     # 先清理 Rust 打包输出
#
# 环境变量：
#   BUNDLE_ID     覆盖 CFBundleIdentifier（默认 com.mytunnel.app）
#   APP_VERSION   覆盖 CFBundleShortVersionString（默认取 Cargo 包版本）
#   BUILD_NUMBER  覆盖 CFBundleVersion（默认取 git rev-count）
#   CODESIGN_ID   覆盖签名身份（默认 "-" 即 adhoc）

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# --- 常量 ---
APP_NAME="MyTunnel"
EXECUTABLE_NAME="MyTunnel"
DEFAULT_BUNDLE_ID="com.mytunnel.app"
DIST_DIR="dist/rust"
APP_DIR="${DIST_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RES_DIR="${CONTENTS_DIR}/Resources"

# --- 参数 ---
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
    *) echo "❌ 未知参数：$arg" >&2; exit 2 ;;
  esac
done

# --- 版本号推导 ---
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
CODESIGN_ID="${CODESIGN_ID:--}"  # `-` 表示 adhoc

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
  echo "找不到 Rust 可执行文件：$SRC_EXEC" >&2
  exit 1
fi

# 先生成全部尺寸，以便在图标转换失败时保留原应用。
ICON_SOURCE="assets/AppIcon.png"
if [[ ! -f "$ICON_SOURCE" ]]; then
  echo "找不到应用图标：$ICON_SOURCE" >&2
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

echo "▶ 组装 .app bundle"
rm -rf "$APP_DIR"
mkdir -p "$MACOS_DIR" "$RES_DIR"

# --- 3. 拷贝可执行 ---
cp "$SRC_EXEC" "${MACOS_DIR}/${EXECUTABLE_NAME}"
chmod +x "${MACOS_DIR}/${EXECUTABLE_NAME}"

# --- 4. 写 Info.plist ---
# 关键字段说明：
# - CFBundleIdentifier 用于系统识别应用和处理其通知。
# - LSMinimumSystemVersion 14.0：与 Rust 发布构建的 deployment target 对齐。
# - LSUIElement=false 允许应用出现在 Dock，菜单栏图标由 AppKit 的 NSStatusItem 提供。
# - NSHumanReadableCopyright：占位。
# - NSUserNotificationsUsageDescription 说明应用请求通知权限的用途。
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

# --- 5. 应用图标 ---
cp "$ICON_STAGE/AppIcon.icns" "${RES_DIR}/AppIcon.icns"
for locale in en zh-Hans; do
  mkdir -p "$RES_DIR/$locale.lproj"
  cp "assets/$locale.lproj/InfoPlist.strings" "$RES_DIR/$locale.lproj/"
done

# --- 6. codesign（ad-hoc 或指定身份） ---
echo "▶ codesign"
codesign --force --sign "$CODESIGN_ID" \
  --options runtime \
  --timestamp=none \
  "$APP_DIR"

# --- 7. 校验 ---
echo "▶ 校验 bundle"
codesign --verify --deep --strict --verbose=1 "$APP_DIR" 2>&1 | sed 's/^/   /'
plutil -lint "${CONTENTS_DIR}/Info.plist" > /dev/null
echo "   Info.plist OK"

APP_SIZE="$(du -sh "$APP_DIR" | awk '{print $1}')"
echo
echo "✅ 打包完成：$APP_DIR ($APP_SIZE)"
echo "   双击运行：open $APP_DIR"
echo "   命令行跑：$APP_DIR/Contents/MacOS/$EXECUTABLE_NAME"

if [[ "$DO_OPEN" == "1" ]]; then
  echo
  echo "▶ open $APP_DIR"
  open "$APP_DIR"
fi
