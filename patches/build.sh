#!/usr/bin/env bash
# 一键编译 x-ui-ch 面板补丁二进制（Linux x86_64，musl 全静态）
#
#   ./build.sh          只编 Go（前端 dist 已存在时用这个）
#   ./build.sh --fe     先编前端再编 Go（改了 tsx/css/i18n 必须用这个）
#
# 产物：./x-ui-musl  → scp 到服务器 /root/xui-patch/x-ui.bin.musl
set -e

cd "$(dirname "$0")"
ROOT="$PWD"                      # MSYS 格式 /d/...  给 PATH
WINROOT="$(pwd -W)"              # Windows 格式 D:/...  给 GOCACHE / CC

echo "== root: $WINROOT"

if [ "${1:-}" = "--fe" ]; then
  echo "== 1/2 前端构建"
  ( cd frontend && npm run build )
fi

echo "== 编译 Go（musl 静态）"
export PATH="$ROOT/_tools/go/bin:$PATH"
export GOPROXY=https://goproxy.cn,direct
export GOCACHE="$WINROOT/_gocache"
export GOOS=linux GOARCH=amd64 CGO_ENABLED=1

ZIG="$WINROOT/_tools/zig/zig.exe"
[ -x "$ROOT/_tools/zig/zig.exe" ] || { echo "缺少 zig: $ZIG"; exit 1; }

CC="$ZIG cc -target x86_64-linux-musl" \
  go build -trimpath -ldflags '-s -w -linkmode external -extldflags "-static"' \
  -o x-ui-musl .

echo "== 校验"
ls -lh x-ui-musl
printf 'ELF magic : '; head -c 4 x-ui-musl | od -An -tx1
printf 'daily api : '; grep -ac 'panel/api/daily/traffic' x-ui-musl || true
printf 'daily page: '; grep -ac 'DailyPage-' x-ui-musl || true
printf 'sponsors  : '; grep -ac 'SponsorSlot' x-ui-musl || true   # 期望 0（已屏蔽）

echo
echo "部署："
echo "  scp -C x-ui-musl hermes-vps:/root/xui-patch/x-ui.bin.musl"
echo "  ssh hermes-vps  # 然后按 SKILL.md 里的替换+回滚步骤"
