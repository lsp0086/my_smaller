#!/usr/bin/env bash
# Workaround for zstandard_macos 1.6.x 的 CocoaPods prepare 步骤
# （scripts/sync_zstd.sh）在 pub-cache 物理路径下找不到 zstandard_native。
#
# sync_zstd.sh 解析源码的顺序：
#   1) 无版本号 sibling 目录 ../zstandard_native/src/zstd；
#   2) 从插件目录逐级向上找应用的 .dart_tool/package_config.json。
# CocoaPods 以 realpath 在 pub-cache 内执行 prepare 时，pub-cache 与应用项目
# 位于不同目录子树，向上遍历永远到不了应用的 package_config，于是 pod install
# 报 “zstd source not found ... Run from app or plugin: flutter pub get”。
#
# 本脚本在 hosted 镜像目录创建期望的无版本 sibling 符号链接
#   hosted/<mirror>/zstandard_native -> zstandard_native-<version>
# 使第 1) 步探测成功。幂等，可在 flutter pub get / flutter clean 后重复运行；
# 本地 build_macos.command 与 CI（GitHub Actions）调用同一份，行为一致。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PUB_CACHE_DIR="${PUB_CACHE:-$HOME/.pub-cache}"
HOSTED="$PUB_CACHE_DIR/hosted"

NATIVE_DIR=""

# 1) 优先用当前项目 package_config.json 解析到的精确 zstandard_native 绝对路径。
PC="$ROOT/.dart_tool/package_config.json"
if [[ -f "$PC" ]]; then
  URI="$(grep -A2 '"name": "zstandard_native"' "$PC" 2>/dev/null \
    | grep '"rootUri"' \
    | sed -n 's/.*"rootUri": "\(file:\/\/[^"]*\)".*/\1/p' \
    | head -1 || true)"
  CAND="${URI#file://}"   # file:///Users/x -> /Users/x
  CAND="${CAND%/}"
  if [[ -n "$CAND" && -d "$CAND/src/zstd" && -f "$CAND/src/zstd/zstd.h" ]]; then
    NATIVE_DIR="$CAND"
  fi
fi

# 2) 回退：在 hosted/<mirror>/ 下 glob zstandard_native-*（pub 缓存通常单版本）。
if [[ -z "$NATIVE_DIR" ]]; then
  if [[ ! -d "$HOSTED" ]]; then
    echo "fix_zstd: 未找到 $HOSTED，请先执行 flutter pub get。"
    exit 0
  fi
  shopt -s nullglob
  DIRS=("$HOSTED"/*/zstandard_native-*)
  shopt -u nullglob || true
  if [[ ${#DIRS[@]} -eq 0 ]]; then
    echo "fix_zstd: $HOSTED 下未找到 zstandard_native-*，请先执行 flutter pub get。"
    exit 0
  fi
  # glob 已按路径排序；取最后一个（缓存里若有多个版本，通常即最新解析版）。
  NATIVE_DIR="${DIRS[${#DIRS[@]}-1]}"
fi

MIRROR_DIR="$(dirname "$NATIVE_DIR")"
TARGET_NAME="$(basename "$NATIVE_DIR")"
LINK="$MIRROR_DIR/zstandard_native"

# 无版本路径若是真实目录（官方发布不会这样），不触碰，避免误删数据。
if [[ -e "$LINK" && ! -L "$LINK" ]]; then
  echo "fix_zstd: $LINK 是真实目录而非符号链接，跳过，请人工确认。"
  exit 0
fi

# 相对符号链接（同 mirror 目录内）；-n 不跟随目录链接、-f 幂等替换已存在链接。
ln -sfn "$TARGET_NAME" "$LINK"
echo "fix_zstd: $LINK -> $TARGET_NAME"
