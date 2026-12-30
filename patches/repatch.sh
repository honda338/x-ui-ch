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
#   ./repatch.sh --to v3.13.5           一键跨版本：拉新 tag → apply 旧基线补丁（已知冲突自动解）
#                                        → npm install(按需) → build → deploy → 恢复中文菜单
#   ./repatch.sh --to v3.13.5 --dry-run 只做到「分支打好补丁」，不 build/deploy（先看冲突用）
#
# 前提：本机已装 git-bash 工具链（_tools/go + _tools/zig）、能 IPv6 直连服务器。
set -e
cd "$(dirname "$0")"

V6='2607:9d00:2000:204::67c3:909b'
SSH=(ssh -6 -p 9968 -o StrictHostKeyChecking=no -o LogLevel=ERROR "root@[$V6]")
SCP=(scp -6 -o StrictHostKeyChecking=no -o LogLevel=ERROR)
T0=$(date +%s)
MODE=auto
TARGET=""
DRY_RUN=0
args=("$@")
i=0
while [ $i -lt ${#args[@]} ]; do
  a="${args[$i]}"
  case "$a" in
    --force) MODE=force ;;
    --cn) MODE=cn ;;
    --to) MODE=to; i=$((i+1)); TARGET="${args[$i]:-}" ;;
    --dry-run) DRY_RUN=1 ;;
    "") ;;
    *) echo "用法: $0 [--force|--cn|--to <tag>] [--dry-run]"; exit 2 ;;
  esac
  i=$((i+1))
done
if [ "$MODE" = to ] && [ -z "$TARGET" ]; then
  echo "!! --to 需要版本 tag，例如 ./repatch.sh --to v3.13.5"; exit 2
fi

step() { echo "== $*"; }
elapsed() { echo "   累计 $(( $(date +%s) - T0 )) 秒"; }
PY_BIN=$(command -v python3 || command -v python)
[ -n "$PY_BIN" ] || { echo "!! 找不到 python"; exit 1; }

# ---------- 自动解已知冲突（dist.go / go.mod） ----------
auto_resolve_conflicts() {
  local rc=0
  "$PY_BIN" auto-resolve-conflicts.py . || rc=$?
  return $rc
}

# ---------- 打印新版本 release 的升级注意事项 ----------
release_notes() {
  local tag="$1"
  step "官方 $tag Release 注意事项"
  curl -fsS -m 25 "https://api.github.com/repos/MHSanaei/3x-ui/releases/tags/$tag" -o "$TMP_REL" 2>/dev/null || {
    echo "   （拉 release notes 失败，跳过）"; return 0
  }
  "$PY_BIN" - "$TMP_REL" <<'PYEOF' || echo "   （解析 release notes 失败，跳过）"
import json, re, sys
d = json.load(open(sys.argv[1], encoding='utf-8'))
body = d.get('body') or ''
m = re.search(r'(?m)^#+ .*?(Before you upgrade|Action required).*$', body)
if not m:
    print('   该版本没有 "Before you upgrade" 段')
else:
    seg = body[m.start():m.start()+2600]
    print('\n'.join('   ' + l for l in seg.splitlines()[:40]))
PYEOF
}
TMP_REL=$(mktemp)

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

# ---------- 公共小步骤 ----------
backup_db() {
  step "备份数据库 /etc/x-ui/x-ui.db"
  "${SSH[@]}" 'cp -f /etc/x-ui/x-ui.db /root/x-ui.db.bak.$(date +%Y%m%d_%H%M%S) && ls -1t /root/x-ui.db.bak* | head -1'
}

PATCH_FILE=""
prepare_patch_file() {
  local base_tag="$1"
  PATCH_FILE="../xui-ch-patch-${base_tag}.patch"
  if [ ! -f "$PATCH_FILE" ]; then
    git diff --binary "$base_tag" HEAD > "$PATCH_FILE"
  fi
  step "补丁文件 $PATCH_FILE ($(wc -c < "$PATCH_FILE" | tr -d ' ') 字节)"
}

fetch_tag() {
  local tag="$1"
  step "拉官方 tag $tag"
  if git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
    echo "   本地已有 tag"
  else
    git -c http.proxy=socks5h://127.0.0.1:10808 fetch origin tag "$tag"
  fi
}

# ---------- 准备补丁分支：checkout → apply 旧基线补丁 → 自动解已知冲突 → commit ----------
# 参数: $1=版本号(不带 v) $2=旧基线 tag $3=补丁文件；返回 2 = 有未解冲突
patch_branch() {
  local new_ver="$1" base_tag="$2" patch_file="$3"
  step "分支 patch-$new_ver 打补丁（基线 $base_tag）"
  if git show-ref --verify --quiet "refs/heads/patch-$new_ver"; then
    git checkout -q "patch-$new_ver"
  else
    git checkout -q -b "patch-$new_ver" "v$new_ver"
  fi
  if [ "$(git rev-parse HEAD)" = "$(git rev-parse "v$new_ver^{commit}")" ]; then
    local rc=0
    git apply --3way --whitespace=nowarn "$patch_file" || rc=$?
    if [ -n "$(git diff --name-only --diff-filter=U)" ]; then
      if ! auto_resolve_conflicts; then
        echo "!! 补丁冲突不在已知模式内，需要人工："
        echo "   冲突文件: $(git diff --name-only --diff-filter=U | tr '\n' ' ')"
        echo "   解决后: git add -A && git -c user.name=honda338 -c user.email=honda338@users.noreply.github.com commit --no-verify -m 'x-ui-ch patch on v$new_ver'"
        echo "   再跑:   ./repatch.sh --force"
        return 2
      fi
    elif [ "$rc" -ne 0 ]; then
      echo "!! git apply 失败（无冲突文件，rc=$rc）"
      return 2
    fi
    git add -A
    if git diff --cached --quiet; then
      echo "   补丁内容与分支一致，无需提交"
    else
      git -c user.name=honda338 -c user.email=honda338@users.noreply.github.com commit -q --no-verify \
        -m "x-ui-ch patch on v$new_ver"
      echo "   补丁已提交 $(git rev-parse --short HEAD)"
    fi
  else
    echo "   分支已有补丁提交，跳过 apply"
  fi
}

# ---------- 公共后段：npm install(按需) → build → deploy ----------
install_build_deploy() {
  local base_tag="$1" new_ver="$2"
  step "前端依赖"
  if git diff --quiet "$base_tag" "v$new_ver" -- frontend/package.json; then
    echo "   package.json 无变化，跳过 npm install"
  else
    ( cd frontend && HTTPS_PROXY=http://127.0.0.1:10809 HTTP_PROXY=http://127.0.0.1:10809 npm install )
  fi
  step "编译 build.sh --fe"
  bash build.sh --fe
  step "部署 deploy.sh --fe --no-build"
  bash deploy.sh --fe --no-build
}

# ---------- 全路：服务器已是新版本，需要重编补丁 ----------
full_patch() {
  local base_tag new_ver
  base_tag=$(git tag --merged HEAD --sort=-v:refname | head -1)
  new_ver="$SV"
  [ -n "$new_ver" ] || { echo "!! 读不到服务器版本"; exit 1; }
  step "全路：本地补丁基线 $base_tag → 服务器 v$new_ver"
  backup_db
  prepare_patch_file "$base_tag"
  fetch_tag "v$new_ver"
  patch_branch "$new_ver" "$base_tag" "$PATCH_FILE"
  install_build_deploy "$base_tag" "$new_ver"
}

# ---------- --to：本地直接跨到目标版本（不必等服务器官方更新） ----------
to_patch() {
  local target_ver="${TARGET#v}" base_tag
  if ! git cat-file -e HEAD:internal/web/controller/daily.go 2>/dev/null; then
    echo "!! 当前分支不含面板补丁（缺 daily.go），先切到 patch-* 分支"; exit 1
  fi
  git rev-parse -q --verify "HEAD" >/dev/null
  base_tag=$(git tag --merged HEAD --sort=-v:refname | head -1)
  step "一键跨版本：基线 $base_tag → 目标 v$target_ver（服务器现为 v${SV:-?}）"
  release_notes "v$target_ver"
  backup_db
  prepare_patch_file "$base_tag"
  fetch_tag "v$target_ver"
  patch_branch "$target_ver" "$base_tag" "$PATCH_FILE" || exit $?
  if [ "$DRY_RUN" = 1 ]; then
    echo "== --dry-run：分支 patch-$target_ver 已打好补丁，未编译 / 未部署"
    return 0
  fi
  install_build_deploy "$base_tag" "$target_ver"
  recover_cn
}

# ---------- 验证（一次 ssh 拿全） ----------
verify() {
  step "验证"
  "${SSH[@]}" 'bash -s' <<'REMOTE'
echo "   版本: $(/usr/local/x-ui/x-ui -v 2>/dev/null | tail -1)"
echo "   x-ui: $(systemctl is-active x-ui)   xray: $(pgrep -f xray-linux >/dev/null && echo active || echo DOWN)"
echo "   daily接口: $(grep -ac "panel/api/daily/traffic" /usr/local/x-ui/x-ui)  optip接口: $(grep -ac "panel/api/optip" /usr/local/x-ui/x-ui)  DailyPage: $(grep -ac "DailyPage-" /usr/local/x-ui/x-ui)"
echo "   中文菜单: $(grep -c "每日流量" /usr/bin/x-ui 2>/dev/null || true)"
BP=$(sqlite3 /etc/x-ui/x-ui.db "select value from settings where key='webBasePath'" 2>/dev/null)
echo "   面板入口 $BP: $(curl -sk -o /dev/null -w '%{http_code}' -H 'Host: heat.hondac.top:2087' --max-time 6 "https://127.0.0.1:2087${BP}")"
echo "   daily API 未登录(应401): $(curl -sk -o /dev/null -w '%{http_code}' -H 'Host: heat.hondac.top:2087' -H 'X-Requested-With: XMLHttpRequest' --max-time 6 "https://127.0.0.1:2087${BP}panel/api/daily/traffic")"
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

if [ "$MODE" = to ]; then
  to_patch
  verify
  elapsed
  exit 0
fi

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
