#!/usr/bin/env bash
# scripts/make-dmg.sh
#
# 把 dist/rust/MyTunnel.app 打包成 dist/rust/MyTunnel-<version>.dmg，供直接分发。
#
# 设计约束：
# - **零外部依赖**：只用系统自带 hdiutil 和 ditto，不需要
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
#   scripts/make-dmg.sh --no-build   # 假设 dist/rust/MyTunnel.app 已存在，只打 DMG
#   scripts/make-dmg.sh --open       # 打完 DMG 自动 open
#
# 环境变量：
#   APP_VERSION   覆盖版本号（默认取 dist/rust/MyTunnel.app/Contents/Info.plist）
#   DMG_NAME      覆盖 DMG 卷名（默认 "MyTunnel Installer"）

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# --- 常量 ---
APP_NAME="MyTunnel"
DIST_DIR="dist/rust"
APP_PATH="${DIST_DIR}/${APP_NAME}.app"
DMG_VOLNAME="${DMG_NAME:-MyTunnel Installer}"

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

# 在临时目录中组装并验证，成功后才替换产物。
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
