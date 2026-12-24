#!/bin/zsh
# 双击在 Finder 中运行（或终端 ./build_macos.command）：
#   开头双清 -> flutter pub get -> 编译 macOS Release ->
#   把 Runner.app 移动到 dist/ -> 结尾再次双清（dist/ 产物保留）。
# 自己使用、不分发。
set -euo pipefail

# .command 双击时工作目录是 $HOME，先切到脚本所在的项目根。
cd "$(dirname "$0")"

# 双击启动的 Terminal 环境变量很精简，补全用户 shell 配置与 Flutter 路径。
[[ -f "$HOME/.zprofile" ]] && source "$HOME/.zprofile" 2>/dev/null || true
[[ -f "$HOME/.zshrc" ]] && source "$HOME/.zshrc" 2>/dev/null || true
export PATH="$PATH:/Users/mir002/liuyang/flutter_3.38.6/bin:$HOME/flutter/bin:$HOME/.pub-cache/bin"

# 双清：删除 build/ 目录并执行 flutter clean。
# 仅在确认位于 Flutter 项目根（存在 pubspec.yaml）时执行，防止路径异常误删。
double_clean() {
  if [[ ! -f pubspec.yaml ]]; then
    echo "✗ 当前目录不是 Flutter 项目根（缺少 pubspec.yaml），拒绝清理: $PWD" >&2
    exit 1
  fi
  echo "  · 移除 build/ 目录 ..."
  rm -rf build
  rm -rf .dart_tool
  echo "  · flutter clean ..."
  flutter clean
}

echo "==> 项目目录: $PWD"
echo "==> Flutter 环境:"
which flutter
flutter --version

echo ""
echo "======== ① 开头双清 ========"
double_clean

echo ""
echo "==> 拉取依赖 (flutter pub get)"
flutter pub get

# 修复 zstandard_macos 1.6.x 在 pub-cache 物理路径下 CocoaPods prepare
# 找不到 zstandard_native 的问题（创建无版本号 sibling 符号链接），幂等。
bash tool/fix_zstd_macos_sync.sh

echo ""
echo "======== ② 构建 macOS Release ========"
# 优先常规构建（本地有 Apple Development 身份时会签名）。
# 若因证书/团队/签名问题失败，则退化为禁用签名仅编译，保证能产出本地 .app。
if flutter build macos --release; then
  echo "==> 常规签名构建成功"
else
  echo "⚠️  常规构建失败（多为签名/开发团队问题），改用禁用代码签名仅编译..."
  CODE_SIGNING_ALLOWED=NO flutter build macos --release
fi

RELEASE_DIR="build/macos/Build/Products/Release"
DIST_DIR="dist"

# 产物名取 AppInfo.xcconfig 的 PRODUCT_NAME（当前是 my_smaller），不要写死 Runner.app。
APP_SRC="$(find "$RELEASE_DIR" -maxdepth 1 -type d -name '*.app' | head -n 1)"
if [[ -z "$APP_SRC" || ! -d "$APP_SRC" ]]; then
  echo "✗ 构建结束但未找到 .app 产物: $PWD/$RELEASE_DIR" >&2
  exit 1
fi
APP_NAME="$(basename "$APP_SRC")"

echo ""
echo "======== ③ 移动产物到 dist/ ========"
mkdir -p "$DIST_DIR"
# 覆盖 dist 中旧的同名 .app：先删旧 bundle，避免 mv 合并进已存在的 .app 目录。
rm -rf "$DIST_DIR/$APP_NAME"
mv "$APP_SRC" "$DIST_DIR/"

DIST_APP="$DIST_DIR/$APP_NAME"
echo "✅ 已移动: $PWD/$DIST_APP"
echo "   运行: open \"$DIST_APP\""
echo "   若首次被 Gatekeeper 拦截：系统设置 → 隐私与安全性 → 仍要打开；"
echo "   或执行: xattr -dr com.apple.quarantine \"$DIST_APP\""

echo ""
echo "======== ④ 结尾再次双清（dist/ 不受影响）========"
double_clean

echo ""
echo "🎉 全部完成：应用位于 $DIST_APP；build/ 与 .dart_tool 已清理。"
