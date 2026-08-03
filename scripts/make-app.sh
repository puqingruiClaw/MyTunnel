#!/usr/bin/env bash
# scripts/make-app.sh
#
# 把 SwiftPM 产出的裸可执行 `.build/release/MyTunnel` 打包为标准 macOS
# `.app` bundle，产物落到 `dist/MyTunnel.app`。默认走 ad-hoc 签名，
# 用于**本机自用 + 开发联调**；正式分发要走 Sprint 7 T7.1-T7.4 的
# codesign + notarize + DMG 完整链路（见 [PLAN.md § Sprint 7](../PLAN.md)）。
#
# 用法：
#   scripts/make-app.sh           # 完整流程：build + bundle + adhoc sign
#   scripts/make-app.sh --no-build  # 跳过 swift build（假设已有 release 产物）
#   scripts/make-app.sh --open      # 打包完成后 `open` 拉起应用
#   scripts/make-app.sh --clean     # 先清空 dist/
#
# 环境变量：
#   BUNDLE_ID     覆盖 CFBundleIdentifier（默认 com.mytunnel.app）
#   APP_VERSION   覆盖 CFBundleShortVersionString（默认取 CHANGELOG 或 dev）
#   BUILD_NUMBER  覆盖 CFBundleVersion（默认取 git rev-count）
#   CODESIGN_ID   覆盖签名身份（默认 "-" 即 adhoc）

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# --- 常量 ---
APP_NAME="MyTunnel"
EXECUTABLE_NAME="MyTunnel"
DEFAULT_BUNDLE_ID="com.mytunnel.app"
DIST_DIR="dist"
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
  # 从 CHANGELOG 首个 `## [x.y.z]` 抓一次；抓不到给 "0.0.0-dev"
  APP_VERSION="$(grep -m1 -oE '^\## \[[0-9]+\.[0-9]+\.[0-9]+' CHANGELOG.md 2>/dev/null \
    | sed -E 's/^## \[//' || true)"
  APP_VERSION="${APP_VERSION:-0.0.0-dev}"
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
  echo "▶ swift build -c release"
  swift build -c release
fi

BIN_PATH="$(swift build -c release --show-bin-path)"
SRC_EXEC="${BIN_PATH}/${EXECUTABLE_NAME}"
if [[ ! -x "$SRC_EXEC" ]]; then
  echo "❌ 找不到可执行文件：$SRC_EXEC" >&2
  echo "   请先运行 'swift build -c release'（或去掉 --no-build）" >&2
  exit 1
fi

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
# - CFBundleIdentifier：必须存在，否则 UNUserNotificationCenter.current() 会抛
#   NSInternalInconsistencyException（本项目 Sprint 5 review followup 遇到过）。
# - LSMinimumSystemVersion 14.0：Package.swift .macOS(.v14)，SwiftData 前置。
# - LSUIElement=false：显示 Dock 图标 + 主窗口；MenuBarExtra 在 macOS 14 上
#   即使 LSUIElement=false 也会渲染菜单栏图标，两者可并存。
# - NSHumanReadableCopyright：占位。
# - NSUserNotificationsUsageDescription：T5.3 通知场景的一次性授权文案。
cat > "${CONTENTS_DIR}/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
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

# --- 5. 生成占位 AppIcon.icns ---
# 用系统内置的 NetworkIcon.icns 作占位，避免第一次运行看到白纸图标。
# 找不到就跳过（Info.plist 里 CFBundleIconFile 不解析会自动回落到默认图标）。
if command -v sips >/dev/null 2>&1 && command -v iconutil >/dev/null 2>&1; then
  SEED_ICNS=""
  for candidate in \
    "/System/Applications/Utilities/Terminal.app/Contents/Resources/Terminal.icns" \
    "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/NetworkIcon.icns"
  do
    if [[ -f "$candidate" ]]; then
      SEED_ICNS="$candidate"
      break
    fi
  done
  if [[ -n "$SEED_ICNS" ]]; then
    cp "$SEED_ICNS" "${RES_DIR}/AppIcon.icns"
    echo "   AppIcon.icns 使用占位：$(basename "$SEED_ICNS")"
  else
    echo "   ⚠️ 未找到系统占位 icns，AppIcon 将走系统默认"
  fi
fi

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
