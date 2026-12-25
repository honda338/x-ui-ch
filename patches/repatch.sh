#!/usr/bin/env bash
# repatch.sh — 3x-ui 官方更新后一键把补丁打回去（面板补丁 + 中文菜单）
#
#   ./repatch.sh          自动判断：
#                           服务器版本 == 本地补丁基线 且二进制含补丁 → 无事可做
#                           服务器版本 == 补丁基线 但补丁被冲掉   → 快路：装回 /root/xui-patch/x-ui.bin（~15s）
#                           服务器版本 != 补丁基线              → 全路：fetch tag → apply 补丁 → npm install(按需)
#                                                                 → build → deploy → 恢复中文菜单
#   ./repatch.sh --force  强制重编部署（build.sh --fe + deploy.sh --fe --no-build + 中文菜单）
#   ./repatch.sh --cn     只恢复中文菜单脚本（秒级）
#
# 前提：本机已装 git-bash 工具链（_tools/go + _tools/zig）、能 IPv6 直连服务器。
set -e
cd "$(dirname "$0")"

V6='2607:9d00:2000:204::67c3:909b'
SSH=(ssh -6 -p 9968 -o StrictHostKeyChecking=no -o LogLevel=ERROR "root@[$V6]")
SCP=(scp -6 -o StrictHostKeyChecking=no -o LogLevel=ERROR)
T0=$(date +%s)
MODE=auto
case "${1:-}" in
  --force) MODE=force ;;
  --cn) MODE=cn ;;
  "") ;;
  *) echo "用法: $0 [--force|--cn]"; exit 2 ;;
esac

step() { echo "== $*"; }
elapsed() { echo "   累计 $(( $(date +%s) - T0 )) 秒"; }

# ---------- 远端状态（一次 ssh 拿全） ----------
read_state() {
  local out
  out=$("${SSH[@]}" 'echo "VER=$(/usr/local/x-ui/x-ui -v 2>/dev/null | tail -1)"; echo "DAILY=$(grep -ac "panel/api/daily/traffic" /usr/local/x-ui/x-ui 2>/dev/null || true)"; echo "CN=$(grep -c "每日流量" /usr/bin/x-ui 2>/dev/null || true)"; echo "ACT=$(systemctl is-active x-ui 2>/dev/null || true)"')
  SV=$(echo "$out" | sed -n 's/^VER=//p')
  SD=$(echo "$out" | sed -n 's/^DAILY=//p')
  SC=$(echo "$out" | sed -n 's/^CN=//p')
  SA=$(echo "$out" | sed -n 's/^ACT=//p')
  echo "   服务器: x-ui $SV | 补丁接口 ${SD:-?} | 中文菜单 ${SC:-?} | ${SA:-?}"
}

# ---------- 恢复中文菜单（服务器有缓存 /root/xui-ch/x-ui_CN.sh 就直接 cp） ----------
recover_cn() {
  step "恢复中文菜单 /usr/bin/x-ui"
  local cache=/root/xui-ch/x-ui_CN.sh src=../x-ui_CN.sh
  if ! "${SSH[@]}" "test -f $cache"; then
    if [ ! -f "$src" ]; then
      curl -fLs --socks5-hostname 127.0.0.1:10808 -o "$src" \
        https://raw.githubusercontent.com/honda338/x-ui-ch/master/x-ui_CN.sh
    fi
    bash -n "$src"
    "${SSH[@]}" "mkdir -p /root/xui-ch"
    "${SCP[@]}" "$src" "root@[$V6]:$cache"
  fi
  "${SSH[@]}" "bash -n $cache && cp -f /usr/bin/x-ui /usr/bin/x-ui.bak.\$(date +%Y%m%d_%H%M%S) && cp -f $cache /usr/bin/x-ui && chmod 755 /usr/bin/x-ui && echo '   中文菜单已恢复'"
}

# ---------- 快路：服务器版本没变，只是二进制被官方覆盖回原版 ----------
fast_patch() {
  step "快路：装回 /root/xui-patch/x-ui.bin"
  "${SSH[@]}" 'bash -s' <<'REMOTE'
set -e
SRC=/root/xui-patch/x-ui.bin
[ -f "$SRC" ] || { echo "!! 服务器缺 $SRC"; exit 3; }
M=$(head -c 4 "$SRC" | od -An -tx1 | tr -d ' \n')
[ "$M" = "7f454c46" ] || { echo "!! 补丁源不是 ELF"; exit 1; }
grep -aq 'panel/api/daily/traffic' "$SRC" || { echo "!! 补丁源缺 daily 接口"; exit 1; }
ldd "$SRC" 2>&1 | grep -q 'not a dynamic executable' || { echo "!! 补丁源是动态链接，拒绝"; exit 1; }
TS=$(date +%Y%m%d_%H%M%S)
cp -f /usr/local/x-ui/x-ui /usr/local/x-ui/x-ui.bak.$TS
cp -f "$SRC" /usr/local/x-ui/x-ui && chmod 755 /usr/local/x-ui/x-ui
systemctl restart x-ui
for _ in $(seq 1 40); do systemctl is-active --quiet x-ui && break; sleep 0.5; done
if ! systemctl is-active --quiet x-ui; then
  cp -f /usr/local/x-ui/x-ui.bak.$TS /usr/local/x-ui/x-ui
  systemctl restart x-ui
  echo "!! 启动失败，已回滚"; exit 1
fi
ls -1t /usr/local/x-ui/x-ui.bak.* 2>/dev/null | tail -n +3 | xargs -r rm -f
echo "   已装回，备份 x-ui.bak.$TS"
REMOTE
}

# ---------- 全路：服务器是新版本，需要重编补丁 ----------
full_patch() {
  local base_tag base_ver new_ver patch_file
  base_tag=$(git tag --merged HEAD --sort=-v:refname | head -1)
  base_ver=${base_tag#v}
  new_ver="$SV"
  [ -n "$new_ver" ] || { echo "!! 读不到服务器版本"; exit 1; }
  step "全路：本地补丁基线 $base_tag → 服务器 v$new_ver"

  step "1/6 备份数据库 /etc/x-ui/x-ui.db"
  "${SSH[@]}" 'cp -f /etc/x-ui/x-ui.db /root/x-ui.db.bak.$(date +%Y%m%d_%H%M%S) && ls -1t /root/x-ui.db.bak* | head -1'

  patch_file="../xui-ch-patch-${base_tag}.patch"
  if [ ! -f "$patch_file" ]; then
    git diff --binary "$base_tag" HEAD > "$patch_file"
  fi
  echo "   补丁文件: $patch_file ($(wc -c < "$patch_file" | tr -d ' ') 字节)"

  step "2/6 拉官方 tag v$new_ver"
  if git rev-parse -q --verify "refs/tags/v$new_ver" >/dev/null; then
    echo "   本地已有 tag"
  else
    git -c http.proxy=socks5h://127.0.0.1:10808 fetch origin tag "v$new_ver"
  fi

  step "3/6 分支 patch-$new_ver 打补丁"
  if git show-ref --verify --quiet "refs/heads/patch-$new_ver"; then
    git checkout -q "patch-$new_ver"
  else
    git checkout -q -b "patch-$new_ver" "v$new_ver"
  fi
  if [ "$(git rev-parse HEAD)" = "$(git rev-parse "v$new_ver^{commit}")" ]; then
    if ! git apply --3way --whitespace=nowarn "$patch_file"; then
      echo "!! 补丁冲突，需要人工解决："
      echo "   冲突文件: $(git diff --name-only --diff-filter=U | tr '\n' ' ')"
      echo "   解决后: git add -A && git -c user.name=honda338 -c user.email=honda338@users.noreply.github.com commit --no-verify -m 'x-ui-ch patch on v$new_ver'"
      echo "   再跑:   ./repatch.sh --force"
      exit 2
    fi
    git add -A
    git -c user.name=honda338 -c user.email=honda338@users.noreply.github.com commit -q --no-verify \
      -m "x-ui-ch patch on v$new_ver"
    echo "   补丁已提交 $(git rev-parse --short HEAD)"
  else
    echo "   分支已有补丁提交，跳过 apply"
  fi

  step "4/6 前端依赖"
  if git diff --quiet "$base_tag" "v$new_ver" -- frontend/package.json; then
    echo "   package.json 无变化，跳过 npm install"
  else
    ( cd frontend && HTTPS_PROXY=http://127.0.0.1:10809 HTTP_PROXY=http://127.0.0.1:10809 npm install )
  fi

  step "5/6 编译 build.sh --fe"
  bash build.sh --fe

  step "6/6 部署 deploy.sh --fe --no-build"
  bash deploy.sh --fe --no-build
}

# ---------- 验证（一次 ssh 拿全） ----------
verify() {
  step "验证"
  "${SSH[@]}" 'bash -s' <<'REMOTE'
echo "   版本: $(/usr/local/x-ui/x-ui -v 2>/dev/null | tail -1)"
echo "   x-ui: $(systemctl is-active x-ui)   xray: $(pgrep -f xray-linux >/dev/null && echo active || echo DOWN)"
echo "   daily接口: $(grep -ac "panel/api/daily/traffic" /usr/local/x-ui/x-ui)  optip接口: $(grep -ac "panel/api/optip" /usr/local/x-ui/x-ui)  DailyPage: $(grep -ac "DailyPage-" /usr/local/x-ui/x-ui)"
echo "   中文菜单: $(grep -c "每日流量" /usr/bin/x-ui 2>/dev/null || true)"
echo "   heat: $(curl -sk -o /dev/null -w "%{http_code}" --resolve heat.hondac.top:2087:127.0.0.1 --max-time 6 https://heat.hondac.top:2087/heat/)"
echo "   磁盘: $(df -h / | awk "NR==2{print \$4}") free"
REMOTE
}

# ---------- 主流程 ----------
if [ "$MODE" = cn ]; then
  recover_cn
  verify
  elapsed
  exit 0
fi

read_state

if [ "$MODE" = force ]; then
  step "强制重编部署"
  bash build.sh --fe
  bash deploy.sh --fe --no-build
  recover_cn
else
  base_tag=$(git tag --merged HEAD --sort=-v:refname | head -1)
  base_ver=${base_tag#v}
  if [ "$SV" = "$base_ver" ]; then
    if [ "${SD:-0}" = 0 ]; then
      if ! fast_patch; then
        echo "快路不可用，转全路重编"
        full_patch
        recover_cn
      fi
    fi
    if [ "${SC:-0}" = 0 ]; then recover_cn; fi
    if [ "${SD:-0}" != 0 ] && [ "${SC:-0}" != 0 ]; then
      echo "已是最新补丁态（$SV），无需操作"
    fi
  else
    echo "   服务器版本 $SV 与本地补丁基线 $base_ver 不同，走全路重编"
    full_patch
    recover_cn
  fi
fi

verify
elapsed
