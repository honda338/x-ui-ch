#!/usr/bin/env bash
# 前端热更新：只构建 dist → tar 传服务器 → 解到 /usr/local/x-ui/dist
# 面板检测到 /usr/local/x-ui/dist/index.html 就改从外置目录读（每请求读盘），
# 所以不用重启 x-ui（xray 不断流）、不用编 Go、不用传 94MB 二进制。~5-10 秒。
#
#   ./push-dist.sh              构建前端 + 上传
#   ./push-dist.sh --no-build   跳过 npm build，直接上传现有 internal/web/dist
set -e
cd "$(dirname "$0")"

V6='2607:9d00:2000:204::67c3:909b'
T0=$(date +%s)

if [ "${1:-}" != "--no-build" ]; then
  echo "== 1/3 前端构建"
  ( cd frontend && npm run build )
fi

echo "== 2/3 上传 dist（IPv6 直连，gzip -1 流式）"
tar -C internal/web/dist -cf - . | gzip -1 | ssh -6 -p 9968 -o StrictHostKeyChecking=no "root@[$V6]" \
  'rm -rf /usr/local/x-ui/dist.new && mkdir -p /usr/local/x-ui/dist.new && gunzip -c | tar -C /usr/local/x-ui/dist.new -xf -'

echo "== 3/3 切换 + 验证"
ssh -6 -p 9968 -o StrictHostKeyChecking=no "root@[$V6]" '
set -e
rm -rf /usr/local/x-ui/dist.old
mv /usr/local/x-ui/dist /usr/local/x-ui/dist.old 2>/dev/null || true
mv /usr/local/x-ui/dist.new /usr/local/x-ui/dist
rm -rf /usr/local/x-ui/dist.old
echo "dist files: $(find /usr/local/x-ui/dist -type f | wc -l)"
curl -sk -o /dev/null -w "panel %{http_code}\n" --max-time 8 https://127.0.0.1:2087/heat/
'

echo "== 总耗时 $(( $(date +%s) - T0 )) 秒"
