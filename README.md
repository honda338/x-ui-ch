# x-ui-ch

3x-ui 中文管理面板，基于 MHSanaei/3x-ui。

## 一键安装

```bash
bash <(curl -Ls https://raw.githubusercontent.com/honda338/x-ui-ch/main/install.sh)
```

运行后选择：

1. **全量安装**（官方 3x-ui + 中文菜单）—— 新机器首次使用
2. **仅更新中文菜单**（不动面板，几秒完成）—— 已装面板升级菜单用
3. **安装每日流量统计**（外挂采集，不动面板二进制）

也可以带参数跳过交互：

```bash
bash <(curl -Ls https://raw.githubusercontent.com/honda338/x-ui-ch/main/install.sh) cn      # 只更新菜单
bash <(curl -Ls https://raw.githubusercontent.com/honda338/x-ui-ch/main/install.sh) full    # 全量安装
bash <(curl -Ls https://raw.githubusercontent.com/honda338/x-ui-ch/main/install.sh) daily   # 装每日流量统计
```

更新中文菜单前会自动备份旧版到 `/usr/bin/x-ui.bak`，下载内容会做语法与身份校验，失败不碰现有菜单。

## 每日流量统计

面板本身只存每个客户端的**累计**上下行，没有时间维度 —— 官方明确拒绝加历史报表（[issue #6353](https://github.com/MHSanaei/3x-ui/issues/6353)）。本项目用外挂采集补上这一块：

- 每 15 分钟读一次面板库 `client_traffics` 的累计值，两次求差，按天累加进独立库
- **不改面板二进制**，`x-ui update` 升级面板不影响采集（cron 跑的是独立副本）
- 独立库默认 `/var/lib/x-ui-ch/daily.db`，按 `Asia/Shanghai` 切天

安装：

```bash
bash <(curl -Ls https://raw.githubusercontent.com/honda338/x-ui-ch/main/install.sh) daily
```

查看：

```bash
x-ui daily            # 最近 14 天明细（按天 + 每用户 + 小计）
x-ui daily 30         # 最近 30 天
x-ui daily-status     # 采集器状态：任务、库大小、最近采集时间
x-ui-daily users 30   # 按用户汇总
x-ui-daily today      # 只看今天
```

也可以直接进菜单选 **30. 每日流量统计**。

数据从安装那一刻开始攒，装之前的量补不回来。换时区或换统计库：

```bash
XUI_DAILY_TZ=Asia/Shanghai XUI_DAILY_DB=/var/lib/x-ui-ch/daily.db x-ui-daily status
```

卸载（保留历史）：`x-ui-daily uninstall`；连数据一起删：`x-ui-daily purge`。

> 面板升级（`x-ui update`）会覆盖 `/usr/bin/x-ui`，菜单 30 的入口消失，重跑 `install.sh cn` 就回来了；采集任务不受影响，一直在跑。

## 证书管理

面板侧边栏「证书管理」页面，一眼看完服务器上所有证书，以及每个域名的**线上实际下发**情况。

- 扫描 `/root/.acme.sh/*/fullchain.cer` 与 `/etc/nginx/ssl/*/fullchain.{pem,cer,crt}`
  （历史备份如 `fullchain.pem.bak-20260921` 自动排除）
- 每张证书显示：域名、签发者（Let's Encrypt / 自签）、有效期、剩余天数、SAN、来源路径
- 剩余天数分级：>30 天绿 / 15-30 天黄 / 8-14 天橙 / ≤7 天红
- 线上探测：从 nginx 配置提取全部 `server_name`，逐个 TLS 握手抓**实际下发**的证书
  —— CF 橙云背后的域名会显示 CF 边缘证书（Google Trust Services），
  能看出"源站证书"和"用户实际看到的证书"是两张不同的东西
- 三种异常各自标记：域名不匹配 / 即将过期 / 探测失败

接口：`GET /panel/api/certs/list`（只读，并发探测 4 个域名，单域名超时 6 秒）

## 面板内页面（编译补丁，可选）

命令行能看到每日流量了，但要让「每日流量」出现在面板左侧菜单，必须重编面板——3x-ui v3 的前端是 React，产物用 `embed.FS` 烧进 Go 二进制，没有插件或外部目录机制。

补丁 = 官方 v3.12.0 + `DailyPage` 页面 + `/panel/api/daily/traffic` 接口，数据仍读外挂采集库。

编译（Windows 本机，zig 交叉编译，不需要 Docker）：

```bash
D:\five\3x-ui-daily\build.sh
# 产物 D:\five\3x-ui-daily\src\build\x-ui
```

部署：

```bash
scp D:/five/3x-ui-daily/src/build/x-ui root@<vps>:/root/xui-patch/x-ui.bin
```

服务器上执行 `x-ui` → 菜单 **31 重打流量补丁**（或 `x-ui patch`）。脚本会校验 ELF 和接口、备份原二进制、替换、重启，启动失败自动回滚。

> `x-ui update` 会把二进制换回官方版，菜单 31 消失——再跑一次 31 就回来了。补丁基于 v3.12.0，官方升大版本后需要重新编译。

## 做了什么

1. 安装 MHSanaei 官方 3x-ui（全量模式）
2. 用中文版管理脚本 `x-ui_CN.sh` 替换默认菜单
3. 包含 BBR 加速管理（基于 chiakge 的 tcp.sh）
4. 可选的每日流量统计（独立采集器 `x-ui_daily.sh`）

## 使用

安装完成后输入：

```bash
x-ui
```

即可进入中文管理菜单。

## 致谢

- [MHSanaei/3x-ui](https://github.com/MHSanaei/3x-ui) - 原版面板
- [chiakge/Linux-NetSpeed](https://github.com/chiakge/Linux-NetSpeed) - BBR 加速脚本
