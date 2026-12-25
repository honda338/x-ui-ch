#!/usr/bin/env bash
# 一键：编译 → 上传(IPv6直连) → 备份替换 → 重启 → 验证 → 失败自动回滚
#   ./deploy.sh            只编 Go（没改前端）
#   ./deploy.sh --fe       前端+Go（改了 tsx/css/i18n 用这个，也才多 3.5 秒）
#   ./deploy.sh --no-build 跳过编译，直接传现有 x-ui-musl（已 build 过时省 5-90 秒）
#   两个 flag 可叠加：./deploy.sh --fe --no-build
# 只改前端时更快的路：push-dist.sh（传 dist 不重启，秒级、不断流）
set -e
cd "$(dirname "$0")"

V6='2607:9d00:2000:204::67c3:909b'
T0=$(date +%s)
FE=0; NOBUILD=0
for a in "$@"; do
  case "$a" in
    --fe) FE=1 ;;
    --no-build) NOBUILD=1 ;;
    *) echo "未知参数: $a"; exit 2 ;;
  esac
done

echo "== 1/3 编译"
if [ "$NOBUILD" = 1 ]; then
  [ -f x-ui-musl ] || { echo "缺少 x-ui-musl，先 ./build.sh --fe"; exit 1; }
  echo "跳过编译（--no-build）"
elif [ "$FE" = 1 ]; then
  ./build.sh --fe
else
  ./build.sh
fi

echo "== 2/3 上传（IPv6 直连，gzip -1 流式：101MB→40MB，37s→15s）"
time gzip -1 -c x-ui-musl | ssh -6 -p 9968 -o StrictHostKeyChecking=no "root@[$V6]" \
  'cat > /root/xui-patch/x-ui.bin.incoming.gz && gunzip -f /root/xui-patch/x-ui.bin.incoming.gz'

echo "== 3/3 部署+验证"
ssh -6 -p 9968 -o StrictHostKeyChecking=no "root@[$V6]" 'bash -s' <<'REMOTE'
set -e
F=/root/xui-patch/x-ui.bin.incoming
M=$(head -c 4 $F | od -An -tx1 | tr -d ' \n')
[ "$M" = "7f454c46" ] || { echo "!! 不是 ELF ($M)，中止"; exit 1; }
grep -aq 'panel/api/daily/traffic' $F || { echo "!! 缺 daily 接口，中止"; exit 1; }
ldd $F 2>&1 | grep -q 'not a dynamic executable' || { echo "!! 动态链接（glibc），CentOS7 上起不来，中止"; exit 1; }
TS=$(date +%Y%m%d_%H%M%S)
cp -f /usr/local/x-ui/x-ui /usr/local/x-ui/x-ui.bak.$TS
cp -f $F /usr/local/x-ui/x-ui && chmod 755 /usr/local/x-ui/x-ui
mv -f $F /root/xui-patch/x-ui.bin            # 同步补丁源
systemctl restart x-ui
# 轮询等 active（最多 20s，每 0.5s 一次），而不是死等 10s
UP=0
for _ in $(seq 1 40); do
  if systemctl is-active --quiet x-ui; then UP=1; break; fi
  sleep 0.5
done
if [ "$UP" != 1 ]; then
  echo "!! 启动失败，回滚"
  systemctl status x-ui --no-pager -n 5 2>&1 | tail -5
  cp -f /usr/local/x-ui/x-ui.bak.$TS /usr/local/x-ui/x-ui
  systemctl restart x-ui; sleep 6
  systemctl is-active x-ui && echo "已回滚到 $TS"
  exit 1
fi
ls -1t /usr/local/x-ui/x-ui.bak.* 2>/dev/null | tail -n +3 | xargs -r rm -f
echo "OK active  备份=x-ui.bak.$TS"
# 验证放在同一个 ssh 会话里，少一次往返；HTTP 可能比 is-active 晚 1-2 秒，轮询等它
CODE=000
for _ in $(seq 1 20); do
  CODE=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 3 https://127.0.0.1:2087/heat/ || true)
  [ "$CODE" != "000" ] && break
  sleep 1
done
echo "panel $CODE"
[ "$CODE" != "000" ] || { echo "!! 面板 HTTP 没起来"; exit 1; }
grep -ac 'DailyPage-' /usr/local/x-ui/x-ui | xargs echo 'DailyPage chunks:'
REMOTE

echo "== 总耗时 $(( $(date +%s) - T0 )) 秒"

# --fe 时顺手把 dist 也刷新到外置目录（/usr/local/x-ui/dist），否则外置的旧 dist 会盖住新 embed 前端
if [ "$FE" = 1 ] && [ -d internal/web/dist ]; then
  bash push-dist.sh --no-build
fi
