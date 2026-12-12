#!/bin/bash
# ============================================================
# x-ui-ch · 每日流量统计（外挂采集）
#
# 为什么不改面板二进制：面板只存累计 up/down，没有时间维度；
# 改源码要重编译，且 x-ui update 会覆盖。本脚本独立于面板，
# 每 15 分钟读一次面板库的累计值求差，按天累加进自己的库，
# 面板怎么升级都不受影响（cron 直接调本脚本的副本）。
#
# 用法：
#   x-ui-daily show [天数]    每日明细，默认 14 天
#   x-ui-daily users [天数]   按用户汇总
#   x-ui-daily today          只看今天
#   x-ui-daily status         采集器状态
#   x-ui-daily collect        采集一次（cron 调用）
#   x-ui-daily install        安装采集任务（每 15 分钟）
#   x-ui-daily uninstall      卸载采集任务（保留历史数据）
#   x-ui-daily purge          卸载并删除历史数据
#
# 可用环境变量：
#   XUI_DB_PATH     面板数据库路径（默认 /etc/x-ui/x-ui.db）
#   XUI_DAILY_DB    统计库路径（默认 /var/lib/x-ui-ch/daily.db）
#   XUI_DAILY_TZ    按哪个时区切天（默认 Asia/Shanghai）
# ============================================================

red='\033[0;31m'
green='\033[0;32m'
yellow='\033[0;33m'
blue='\033[0;34m'
plain='\033[0m'

XUI_DAILY_DB="${XUI_DAILY_DB:-/var/lib/x-ui-ch/daily.db}"
XUI_DAILY_TZ="${XUI_DAILY_TZ:-Asia/Shanghai}"
XUI_DAILY_HELPER="${XUI_DAILY_HELPER:-/usr/local/x-ui/x-ui_daily.sh}"
CRON_FILE="${XUI_CRON_FILE:-/etc/cron.d/x-ui-ch-daily}"

function LOGE() { echo -e "${red}[ERR] $* ${plain}" >&2; }
function LOGI() { echo -e "${green}[INF] $* ${plain}"; }
function LOGW() { echo -e "${yellow}[WRN] $* ${plain}"; }

# 面板库路径：环境变量 > 服务 env 的 XUI_DB_FOLDER > 默认
get_db_path() {
    if [[ -n "${XUI_DB_PATH}" ]]; then
        echo "${XUI_DB_PATH}"
        return
    fi
    local folder="/etc/x-ui" envf="/etc/default/x-ui" f
    [[ -r "${envf}" ]] || envf="/etc/sysconfig/x-ui"
    if [[ -r "${envf}" ]]; then
        f="$(grep -E '^XUI_DB_FOLDER=' "${envf}" | head -1 | cut -d= -f2-)"
        [[ -n "${f}" ]] && folder="${f}"
    fi
    echo "${folder}/x-ui.db"
}

# 字节 -> 人类可读
fmt_bytes() {
    awk -v b="${1:-0}" 'BEGIN {
        split("B KB MB GB TB PB", u, " ")
        i = 1
        while (b >= 1024 && i < 6) { b /= 1024; i++ }
        if (i == 1) printf "%d %s", b, u[i]
        else printf "%.2f %s", b, u[i]
    }'
}

# 按天运算
today_str() { TZ="${XUI_DAILY_TZ}" date +%F; }
days_ago_str() { TZ="${XUI_DAILY_TZ}" date -d "-$(( ${1:-0} )) days" +%F; }

ensure_db() {
    local dir
    dir="$(dirname "${XUI_DAILY_DB}")"
    [[ -d "${dir}" ]] || mkdir -p "${dir}" || return 1
    return 0
}

sql_exec() {
    sqlite3 -batch -cmd ".timeout 5000" "${XUI_DAILY_DB}" "$@"
}

# ---------- 采集（cron 调用） ----------
daily_collect() {
    local db now day out rc
    db="$(get_db_path)"
    if [[ ! -f "${db}" ]]; then
        LOGE "面板数据库不存在：${db}"
        return 1
    fi
    ensure_db || { LOGE "无法创建目录：$(dirname "${XUI_DAILY_DB}")"; return 1; }

    now="$(date +%s)"
    day="$(today_str)"
    hour="$(TZ="${XUI_DAILY_TZ}" date +'%F %H')"

    out="$(sql_exec 2>&1 <<SQL
PRAGMA journal_mode=WAL;
CREATE TABLE IF NOT EXISTS daily (
    day   TEXT    NOT NULL,
    email TEXT    NOT NULL,
    up    INTEGER NOT NULL DEFAULT 0,
    down  INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (day, email)
);
CREATE TABLE IF NOT EXISTS state (
    email TEXT PRIMARY KEY,
    up    INTEGER NOT NULL DEFAULT 0,
    down  INTEGER NOT NULL DEFAULT 0,
    ts    INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS hourly (
    hour  TEXT    NOT NULL,
    email TEXT    NOT NULL,
    up    INTEGER NOT NULL DEFAULT 0,
    down  INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (hour, email)
);
ATTACH DATABASE '${db}' AS p;
BEGIN IMMEDIATE;
DROP TABLE IF EXISTS temp.ns;
CREATE TEMP TABLE ns AS
    SELECT email, up, down FROM p.client_traffics WHERE email IS NOT NULL;
INSERT INTO daily (day, email, up, down)
    SELECT '${day}', n.email,
           CASE WHEN n.up   >= s.up   THEN n.up   - s.up   ELSE n.up   END,
           CASE WHEN n.down >= s.down THEN n.down - s.down ELSE n.down END
      FROM ns n JOIN state s ON s.email = n.email
     WHERE 1
    ON CONFLICT (day, email) DO UPDATE
       SET up = up + excluded.up, down = down + excluded.down;
INSERT INTO hourly (hour, email, up, down)
    SELECT '${hour}', n.email,
           CASE WHEN n.up   >= s.up   THEN n.up   - s.up   ELSE n.up   END,
           CASE WHEN n.down >= s.down THEN n.down - s.down ELSE n.down END
      FROM ns n JOIN state s ON s.email = n.email
     WHERE 1
    ON CONFLICT (hour, email) DO UPDATE
       SET up = up + excluded.up, down = down + excluded.down;
INSERT INTO state (email, up, down, ts)
    SELECT email, up, down, ${now} FROM ns
     WHERE 1
    ON CONFLICT (email) DO UPDATE
       SET up = excluded.up, down = excluded.down, ts = excluded.ts;
DELETE FROM state WHERE email NOT IN (SELECT email FROM ns);
COMMIT;
DETACH DATABASE p;
SQL
)"
    rc=$?
    if ((rc != 0)); then
        LOGE "采集失败：${out}"
        return 1
    fi
    chmod 600 "${XUI_DAILY_DB}" 2> /dev/null
    return 0
}

# ---------- 渲染：按终端显示宽度对齐（中文/全角占 2 列） ----------
render_rows() {
    printf '%s' "$1" | LC_ALL=C awk '
    BEGIN {
        for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i
        SEP = sprintf("%c", 31)
        print "  " padl("日期", 12) " " padl("用户", 18) " " pad("上行", 10) " " pad("下行", 10) " " pad("合计", 10)
    }
    {
        nf = split($0, F, SEP)
        if (nf < 5) next
        print "  " padl(F[1], 12) " " padl(F[2], 18) " " pad(F[3], 10) " " pad(F[4], 10) " " pad(F[5], 10)
    }
    function pad(s, w,   c, k) {
        c = dw(s); k = w - c; if (k < 0) k = 0
        return sprintf("%*s", k, "") s
    }
    function padl(s, w,   c, k) {
        c = dw(s); k = w - c; if (k < 0) k = 0
        return s sprintf("%*s", k, "")
    }
    function dw(s,   n, i, w, o) {
        n = length(s); w = 0; i = 1
        while (i <= n) {
            o = ORD[substr(s, i, 1)] + 0
            if (o < 128) { w++; i++ }
            else if (o < 192) { i++ }
            else if (o < 224) { w++; i += 2 }
            else if (o < 240) { w += 2; i += 3 }
            else { w += 2; i += 4 }
        }
        return w
    }
    '
}

need_db() {
    if [[ ! -f "${XUI_DAILY_DB}" ]]; then
        LOGE "还没有采集数据：${XUI_DAILY_DB}"
        echo -e "${yellow}先安装采集器：x-ui-daily install${plain}"
        return 1
    fi
    return 0
}

# ---------- 查看：每日明细 + 当天合计 ----------
daily_show() {
    local days="${1:-14}" start rows tsv day email up down t_up t_down
    [[ "${days}" =~ ^[0-9]+$ ]] || days=14
    need_db || return 1
    start="$(days_ago_str $((days - 1)))"

    tsv="$(sql_exec -separator $'\t' "SELECT day, email, up, down FROM daily WHERE day >= '${start}' ORDER BY day DESC, (up + down) DESC;" 2>&1)"
    tsv="${tsv//$'\r'/}"
    if [[ "${tsv}" == "Error:"* || "${tsv}" == *"no such table"* ]]; then
        LOGE "查询失败：${tsv%%$'\n'*}"
        return 1
    fi

    echo -e "\n${green}===== 每日流量（时区 ${XUI_DAILY_TZ}，最近 ${days} 天）=====${plain}"
    if [[ -z "${tsv}" ]]; then
        echo -e "${yellow}（这个区间还没有记录，采集从安装当天开始攒）${plain}"
        return 1
    fi

    # 按天分组渲染，每天末尾补一行小计
    local rows="" cur_day="" d_up=0 d_down=0 s_up=0 s_down=0
    while IFS=$'\t' read -r day email up down; do
        [[ -z "${day}" ]] && continue
        up=${up:-0}
        down=${down:-0}
        if [[ -n "${cur_day}" && "${day}" != "${cur_day}" ]]; then
            rows+="${cur_day}"$'\x1f'"└─ 小计"$'\x1f'"$(fmt_bytes "${d_up}")"$'\x1f'"$(fmt_bytes "${d_down}")"$'\x1f'"$(fmt_bytes $((d_up + d_down)))"$'\n'
            d_up=0
            d_down=0
        fi
        cur_day="${day}"
        d_up=$((d_up + up))
        d_down=$((d_down + down))
        s_up=$((s_up + up))
        s_down=$((s_down + down))
        rows+="${day}"$'\x1f'"${email}"$'\x1f'"$(fmt_bytes "${up}")"$'\x1f'"$(fmt_bytes "${down}")"$'\x1f'"$(fmt_bytes $((up + down)))"$'\n'
    done <<< "${tsv}"
    if [[ -n "${cur_day}" ]]; then
        rows+="${cur_day}"$'\x1f'"└─ 小计"$'\x1f'"$(fmt_bytes "${d_up}")"$'\x1f'"$(fmt_bytes "${d_down}")"$'\x1f'"$(fmt_bytes $((d_up + d_down)))"$'\n'
    fi

    render_rows "${rows}"
    echo -e "  ── 区间合计：上行 $(fmt_bytes "${s_up}") / 下行 $(fmt_bytes "${s_down}") / 合计 ${blue}$(fmt_bytes $((s_up + s_down)))${plain}"
}

# ---------- 查看：按用户汇总 ----------
daily_users() {
    local days="${1:-30}" start rows email up down t_up=0 t_down=0
    [[ "${days}" =~ ^[0-9]+$ ]] || days=30
    need_db || return 1
    start="$(days_ago_str $((days - 1)))"

    rows=""
    local tsv
    tsv="$(sql_exec -separator $'\t' "SELECT email, SUM(up), SUM(down) FROM daily WHERE day >= '${start}' GROUP BY email ORDER BY (SUM(up) + SUM(down)) DESC;" 2>&1)"
    tsv="${tsv//$'\r'/}"
    echo -e "\n${green}===== 按用户汇总（最近 ${days} 天）=====${plain}"
    if [[ -z "${tsv}" ]]; then
        echo -e "${yellow}（还没有记录）${plain}"
        return 1
    fi
    while IFS=$'\t' read -r email up down; do
        [[ -z "${email}" ]] && continue
        up=${up:-0}
        down=${down:-0}
        t_up=$((t_up + up))
        t_down=$((t_down + down))
        rows+="$(fmt_bytes $((up + down)))"$'\x1f'"${email}"$'\x1f'"$(fmt_bytes "${up}")"$'\x1f'"$(fmt_bytes "${down}")"$'\n'
    done <<< "${tsv}"
    printf '%s' "${rows}" | LC_ALL=C awk '
    BEGIN {
        for (i = 1; i < 256; i++) ORD[sprintf("%c", i)] = i
        SEP = sprintf("%c", 31)
        print "  " pad("合计", 12) " " padl("用户", 18) " " pad("上行", 10) " " pad("下行", 10)
    }
    {
        nf = split($0, F, SEP); if (nf < 4) next
        print "  " pad(F[1], 12) " " padl(F[2], 18) " " pad(F[3], 10) " " pad(F[4], 10)
    }
    function pad(s, w,   c, k) { c = dw(s); k = w - c; if (k < 0) k = 0; return sprintf("%*s", k, "") s }
    function padl(s, w,   c, k) { c = dw(s); k = w - c; if (k < 0) k = 0; return s sprintf("%*s", k, "") }
    function dw(s,   n, i, w, o) {
        n = length(s); w = 0; i = 1
        while (i <= n) {
            o = ORD[substr(s, i, 1)] + 0
            if (o < 128) { w++; i++ }
            else if (o < 192) { i++ }
            else if (o < 224) { w++; i += 2 }
            else if (o < 240) { w += 2; i += 3 }
            else { w += 2; i += 4 }
        }
        return w
    }
    '
    echo -e "  ── 合计：上行 $(fmt_bytes "${t_up}") / 下行 $(fmt_bytes "${t_down}") / 合计 ${blue}$(fmt_bytes $((t_up + t_down)))${plain}"
}

# ---------- 状态 ----------
daily_status() {
    local db cron_state="未安装" last_ts last_day size rows n first_day
    db="$(get_db_path)"
    [[ -f "${CRON_FILE}" ]] && cron_state="${green}已安装${plain}（每 15 分钟）"
    echo -e "\n${green}===== 每日流量采集器 =====${plain}"
    echo -e "  面板库      : ${db}$([[ -f "${db}" ]] && echo "" || echo " ${red}(不存在)${plain}")"
    echo -e "  统计库      : ${XUI_DAILY_DB}$([[ -f "${XUI_DAILY_DB}" ]] && echo "" || echo " ${yellow}(未创建)${plain}")"
    echo -e "  切天时区    : ${XUI_DAILY_TZ}"
    echo -e "  采集任务    : ${cron_state}"
    if [[ -f "${XUI_DAILY_DB}" ]]; then
        size="$(du -h "${XUI_DAILY_DB}" 2> /dev/null | cut -f1)"
        echo -e "  库大小      : ${size}"
        rows="$(sql_exec "SELECT (SELECT COUNT(*) FROM daily), (SELECT MIN(day) FROM daily), (SELECT MAX(day) FROM daily), (SELECT MAX(ts) FROM state);" 2> /dev/null)"
        IFS='|' read -r n first_day last_day last_ts <<< "${rows}"
        if [[ -n "${n}" && "${n}" != "0" ]]; then
            echo -e "  已记录      : ${n} 条，${first_day} ~ ${last_day}"
            if [[ -n "${last_ts}" && "${last_ts}" != "0" ]]; then
                echo -e "  最近采集    : $(date -d "@${last_ts}" '+%F %T')（$((($(date +%s) - last_ts) / 60)) 分钟前）"
            fi
        else
            echo -e "  已记录      : ${yellow}暂无${plain}（首采只建基线，下一个采样点起才有数据）"
        fi
    fi
    echo -e "\n  ${yellow}提示：升级面板（x-ui update）不会影响采集；${plain}"
    echo -e "  ${yellow}但中文菜单会被覆盖，重跑 install.sh cn 即可恢复菜单入口。${plain}"
}

# ---------- 安装 / 卸载 ----------
daily_install() {
    local src="${BASH_SOURCE[0]}"
    if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
        LOGE "需要 root 权限"
        return 1
    fi
    if [[ ! -x "$(command -v sqlite3)" ]] && [[ ! -x "$(command -v python3)" ]]; then
        LOGE "需要 sqlite3"
        return 1
    fi

    mkdir -p "$(dirname "${XUI_DAILY_HELPER}")" || return 1
    if [[ "$(readlink -f "${src}")" != "$(readlink -f "${XUI_DAILY_HELPER}" 2>/dev/null)" ]]; then
        cp -f "${src}" "${XUI_DAILY_HELPER}" || { LOGE "无法写入 ${XUI_DAILY_HELPER}"; return 1; }
    fi
    chmod +x "${XUI_DAILY_HELPER}"

    cat > "${CRON_FILE}" <<EOF
# x-ui-ch 每日流量采集（15 分钟一次）
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
HOME=/root
LANG=en_US.UTF-8
*/15 * * * * root ${XUI_DAILY_HELPER} collect >> /var/log/x-ui-ch-daily.log 2>&1
EOF
    chmod 644 "${CRON_FILE}"

    # 立刻采一次做基线，否则第一天的量会从安装时刻起算
    daily_collect || { LOGE "首次采集失败，请检查面板库路径"; return 1; }

    LOGI "采集已启动：每 15 分钟一次"
    echo -e "  脚本：${XUI_DAILY_HELPER}"
    echo -e "  任务：${CRON_FILE}"
    echo -e "  查看：${blue}x-ui-daily show${plain}  或菜单 ${blue}30${plain}"
    echo -e "  ${yellow}说明：数据从今天开始攒，昨天的量补不回来。${plain}"
}

daily_uninstall() {
    rm -f "${CRON_FILE}"
    LOGI "采集任务已移除"
    if [[ "${1}" == "purge" ]]; then
        rm -f "${XUI_DAILY_DB}"
        LOGW "历史数据已删除：${XUI_DAILY_DB}"
    else
        echo -e "  历史数据保留：${XUI_DAILY_DB}（要一起删用 purge）"
    fi
}

case "${1:-show}" in
    collect) daily_collect ;;
    show) daily_show "${2:-14}" ;;
    today) daily_show 1 ;;
    users) daily_users "${2:-30}" ;;
    status) daily_status ;;
    install) daily_install ;;
    uninstall) daily_uninstall ;;
    purge) daily_uninstall purge ;;
    -h | --help | help)
        sed -n '2,26p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
        ;;
    *)
        LOGE "未知命令：${1}"
        echo "用法：x-ui-daily [show|today|users|status|collect|install|uninstall|purge]"
        exit 1
        ;;
esac
