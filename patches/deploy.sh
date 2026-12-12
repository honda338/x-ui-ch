#!/usr/bin/env bash
# 一键：编译 → 上传(IPv6直连) → 备份替换 → 重启 → 验证 → 失败自动回滚
#   ./deploy.sh          只编 Go（没改前端）
#   ./deploy.sh --fe     前端+Go（改了 tsx/css/i18n 用这个，也才多 3.5 秒）
set -e
cd "$(dirname "$0")"

V6='2607:9d00:2000:204::67c3:909b'
T0=$(date +%s)

echo "== 1/4 编译"
if [ "${1:-}" = "--fe" ]; then
  ./build.sh --fe
else
  ./build.sh
fi

echo "== 2/4 上传（IPv6 直连）"
time scp -6 -C -o StrictHostKeyChecking=no x-ui-musl "root@[$V6]:/root/xui-patch/x-ui.bin.incoming"

echo "== 3/4 部署"
ssh -6 -o StrictHostKeyChecking=no "root@[$V6]" 'bash -s' <<'REMOTE'
set -e
F=/root/xui-patch/x-ui.bin.incoming
M=$(head -c 4 $F | od -An -tx1 | tr -d ' \n')
[ "$M" = "7f454c46" ] || { echo "!! 不是 ELF ($M)，中止"; exit 1; }
grep -aq 'panel/api/daily/traffic' $F || { echo "!! 缺 daily 接口，中止"; exit 1; }
TS=$(date +%Y%m%d_%H%M%S)
cp -f /usr/local/x-ui/x-ui /usr/local/x-ui/x-ui.bak.$TS
cp -f $F /usr/local/x-ui/x-ui && chmod 755 /usr/local/x-ui/x-ui
mv -f $F /root/xui-patch/x-ui.bin            # 同步补丁源
systemctl restart x-ui
sleep 10
if ! systemctl is-active --quiet x-ui; then
  echo "!! 启动失败，回滚"
  systemctl status x-ui --no-pager -n 5 2>&1 | tail -5
  cp -f /usr/local/x-ui/x-ui.bak.$TS /usr/local/x-ui/x-ui
  systemctl restart x-ui; sleep 6
  systemctl is-active x-ui && echo "已回滚到 $TS"
  exit 1
fi
ls -1t /usr/local/x-ui/x-ui.bak.* 2>/dev/null | tail -n +3 | xargs -r rm -f
echo "OK active  备份=x-ui.bak.$TS"
REMOTE

echo "== 4/4 验证"
ssh -6 -o StrictHostKeyChecking=no "root@[$V6]" "curl -sk -o /dev/null -w 'panel %{http_code}\n' --max-time 8 https://127.0.0.1:2087/heat/; grep -ac 'DailyPage-' /usr/local/x-ui/x-ui | xargs echo 'DailyPage chunks:'"

echo "== 总耗时 $(( $(date +%s) - T0 )) 秒"
