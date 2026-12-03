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
