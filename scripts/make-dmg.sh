#!/usr/bin/env bash
# scripts/make-dmg.sh
#
# 把 dist/MyTunnel.app 打包成 dist/MyTunnel-<version>.dmg，供直接分发。
#
# 设计约束：
# - **零外部依赖**：只用系统自带 hdiutil + osascript + sips，不需要
#   `brew install create-dmg`；这样你在任意 macOS 上 clone 项目都能出
#   DMG，朋友那边也不需要装工具就能打开。
# - **ad-hoc / 不公证**：签名和公证的所有工作按需求全部略过。用户双击
#   DMG 里的 app 时会看到 Gatekeeper 提示 "Apple could not verify..."，
#   需要**右键 → 打开**放行一次。属于本次刻意接受的成本，未来 Sprint 7
#   走 Developer ID + notarize 后消失。
# - **纯拖拽体验**：DMG 内布局 = 左边 MyTunnel.app，右边 Applications
#   软链（拖拽即安装的经典交互）。
#
# 用法：
#   scripts/make-dmg.sh              # 完整流程：先跑 make-app.sh，再打 DMG
#   scripts/make-dmg.sh --no-build   # 假设 dist/MyTunnel.app 已存在，只打 DMG
#   scripts/make-dmg.sh --open       # 打完 DMG 自动 open
#
# 环境变量：
#   APP_VERSION   覆盖版本号（默认取 dist/MyTunnel.app/Contents/Info.plist）
#   DMG_NAME      覆盖 DMG 卷名（默认 "MyTunnel Installer"）
#   DMG_WINDOW_W  DMG Finder 窗口宽（默认 600）
#   DMG_WINDOW_H  DMG Finder 窗口高（默认 400）

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# --- 常量 ---
APP_NAME="MyTunnel"
DIST_DIR="dist"
APP_PATH="${DIST_DIR}/${APP_NAME}.app"
DMG_VOLNAME="${DMG_NAME:-MyTunnel Installer}"
WIN_W="${DMG_WINDOW_W:-600}"
WIN_H="${DMG_WINDOW_H:-400}"
ICON_SIZE=100

# --- 参数 ---
DO_BUILD=1
DO_OPEN=0
for arg in "$@"; do
  case "$arg" in
    --no-build) DO_BUILD=0 ;;
    --open)     DO_OPEN=1 ;;
    -h|--help)  sed -n '2,25p' "$0"; exit 0 ;;
    *) echo "❌ 未知参数：$arg" >&2; exit 2 ;;
  esac
done

# --- 1. 确保 .app 存在 ---
if [[ "$DO_BUILD" == "1" ]]; then
  echo "▶ 调用 make-app.sh 生成 $APP_PATH"
  ./scripts/make-app.sh
fi

if [[ ! -d "$APP_PATH" ]]; then
  echo "❌ 找不到 $APP_PATH，请先跑 make-app.sh" >&2
  exit 1
fi

# --- 2. 读取版本号 ---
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

# --- 3. 准备 staging 目录 ---
STAGE_DIR="$(mktemp -d -t mytunnel-dmg-stage)"
trap 'rm -rf "$STAGE_DIR" "${DMG_TMP:-}" 2>/dev/null || true' EXIT

echo "▶ 拷贝 .app 到 staging：$STAGE_DIR"
# 用 ditto 保留扩展属性、软链、可执行位（cp -R 会丢一些属性导致后续挂载后
# 双击 App 时启动失败）。
ditto "$APP_PATH" "${STAGE_DIR}/${APP_NAME}.app"

# --- 4. 计算 DMG 容量：app 尺寸 * 1.3 + 20MB 头部余量，避免 hdiutil 溢出 ---
APP_SIZE_KB="$(du -sk "${STAGE_DIR}/${APP_NAME}.app" | awk '{print $1}')"
DMG_SIZE_MB=$(( APP_SIZE_KB / 1024 * 13 / 10 + 20 ))
echo "   估算 DMG 尺寸 : ${DMG_SIZE_MB}MB (app=${APP_SIZE_KB}KB)"

# --- 5. 创建可读写 DMG ---
DMG_TMP="$(mktemp -t mytunnel-dmg-rw).dmg"
rm -f "$DMG_TMP"
echo "▶ hdiutil create RW dmg"
hdiutil create \
    -srcfolder "$STAGE_DIR" \
    -volname "$DMG_VOLNAME" \
    -fs HFS+ \
    -fsargs "-c c=64,a=16,e=16" \
    -format UDRW \
    -size "${DMG_SIZE_MB}m" \
    "$DMG_TMP" > /dev/null

# --- 6. 挂载 RW DMG，注入 Applications 软链 + Finder 布局 ---
echo "▶ hdiutil attach"
ATTACH_INFO="$(hdiutil attach "$DMG_TMP" -readwrite -noverify -noautoopen)"
MOUNT_DEV="$(echo "$ATTACH_INFO" | grep -E '^/dev/' | head -1 | awk '{print $1}')"
MOUNT_POINT="$(echo "$ATTACH_INFO" | grep -E '^/dev/' | tail -1 \
    | sed -E 's|.*[[:space:]]+(/Volumes/[^[:space:]].*)$|\1|')"
echo "   mount dev     : $MOUNT_DEV"
echo "   mount point   : $MOUNT_POINT"

# 6a. 加 Applications 软链 —— 用户拖拽 app.icon → 软链就完成安装
echo "▶ 添加 /Applications 软链"
ln -s /Applications "${MOUNT_POINT}/Applications"

# 6b. 用 osascript 设置 Finder 布局：窗口大小、图标位置、隐藏工具栏/侧栏
#     Finder 会把这些元数据写到 .DS_Store，convert 成只读 DMG 后固化。
# 注：
# - Finder AppleEvent 权限：在 sandbox / CI 环境下当前 shell 通常没有对
#   Finder 的自动化权限，此时 osascript 会返回 -1728；本地用户直接跑时
#   系统会弹一次授权对话框，同意后长期有效。此错误不作为致命错误，DMG
#   仍可用（只是打开时是默认排列）。
# - `disk "..."` 语法有时会因为挂载点还未在 Finder 数据库注册而失败，
#   sleep 2s 给 Finder 一点时间。
echo "▶ osascript 布局 Finder 窗口"
sleep 2
osascript <<APPLESCRIPT || echo "   (osascript 失败/无权限，跳过布局设置；DMG 仍可用)"
tell application "Finder"
    tell disk "${DMG_VOLNAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 120, ${WIN_W}, $((WIN_H + 120))}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to ${ICON_SIZE}
        set position of item "${APP_NAME}.app" of container window to {150, 200}
        set position of item "Applications" of container window to {450, 200}
        close
        open
        update without registering applications
        delay 1
    end tell
end tell
APPLESCRIPT

# --- 7. sync + detach ---
echo "▶ sync + hdiutil detach"
sync
# 有时候 Finder 还在写 .DS_Store，等一下再 detach
sleep 2
hdiutil detach "$MOUNT_DEV" -force > /dev/null

# --- 8. 转成只读压缩 DMG（UDZO = 通用只读 zlib 压缩）---
echo "▶ hdiutil convert → UDZO 只读压缩"
rm -f "$DMG_FINAL"
hdiutil convert "$DMG_TMP" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -o "$DMG_FINAL" > /dev/null

# --- 9. 校验 ---
echo "▶ hdiutil verify"
hdiutil verify "$DMG_FINAL" 2>&1 | tail -3 | sed 's/^/   /'

DMG_SIZE="$(du -h "$DMG_FINAL" | awk '{print $1}')"
echo
echo "✅ DMG 打包完成：$DMG_FINAL ($DMG_SIZE)"
echo
echo "分发说明（请把下面这段随 DMG 一起发给朋友）："
echo "────────────────────────────────────────────────────"
echo "1. 双击 MyTunnel-${APP_VERSION}.dmg 挂载"
echo "2. 把 MyTunnel 图标拖到 Applications"
echo "3. 首次启动被 Gatekeeper 拦时："
echo "   Finder 打开 Applications → 右键 MyTunnel.app → 选\"打开\""
echo "   → 弹窗里再点\"打开\"（此步一次即可，之后双击直接开）"
echo "4. 系统要求：Apple Silicon Mac + macOS 14 Sonoma 或更新"
echo "────────────────────────────────────────────────────"

if [[ "$DO_OPEN" == "1" ]]; then
  echo
  echo "▶ open $DMG_FINAL"
  open "$DMG_FINAL"
fi
