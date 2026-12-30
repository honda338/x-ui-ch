# 面板补丁：每日流量页 + 屏蔽赞助商

基于官方 [MHSanaei/3x-ui](https://github.com/MHSanaei/3x-ui) **v3.13.0** 的前端/后端补丁，
配合本仓库的 `x-ui_daily.sh` 采集器使用。

## 补丁内容

| 文件 | 改动 |
|---|---|
| `internal/web/controller/daily.go` | 新增：只读 sqlite 接口，读 `/var/lib/x-ui-ch/daily.db` |
| `internal/web/controller/api.go` | 注册 `NewDailyController(api.Group("/daily"))` → `GET /panel/api/daily/traffic` |
| `frontend/src/pages/daily/DailyPage.tsx` + `.css` | 新增：堆叠柱状图页面（日/周/月，悬停联动高亮，图例过滤） |
| `frontend/src/routes/panelRoutes.tsx` | 加 `/daily` 路由和菜单；**删除 `/sponsors` 路由** |
| `frontend/src/pages/index/IndexPage.tsx` | **删除仪表盘 SponsorSlot** |
| `frontend/src/pages/login/LoginPage.tsx` | **删除登录页 SponsorSlot** |
| `internal/web/translation/*.json` | 14 个语言加 `menu.dailyTraffic` / `pages.daily.title` |

接口返回：

```json
{ "success": true, "obj": {
    "rows": [{"day":"2026-12-12","email":"me","up":123,"down":456}],
    "state": [{"email":"me","up":0,"down":0,"ts":0}],
    "dbPath": "/var/lib/x-ui-ch/daily.db",
    "available": true, "generatedAt": 0 } }
```

## 应用方式

```bash
git clone --depth 1 --branch v3.13.0 https://github.com/MHSanaei/3x-ui.git 3x-ui
cd 3x-ui
git apply --3way /path/to/xui-ch-panel-v3.13.0.patch
cp /path/to/build.sh .
./build.sh --fe        # 先编前端再编 Go，产物 x-ui-musl
```

## 编译环境

- Go **1.27.5**（3x-ui v3.12 的 go.mod 要求 go 1.27.4+）
- zig **0.17.1** 充当交叉 C 编译器（3x-ui 用 CGO 编 sqlite）
- 必须 `-target x86_64-linux-musl` + `-linkmode external -extldflags "-static"`，
  **gnu 目标会产出要求 GLIBC_2.28 的二进制，在 CentOS 7（glibc 2.17）上直接起不来**

把两个工具解压到 `_tools/go` 和 `_tools/zig`，`build.sh` 会自动引用。

## 部署

```bash
scp -C x-ui-musl root@<vps>:/root/xui-patch/x-ui.bin.musl
```

服务器上备份原二进制 → 替换 `/usr/local/x-ui/x-ui` → `systemctl restart x-ui`，
启动失败立即回滚到 `x-ui.bak.<时间戳>`。

注意 `x-ui update` 会把二进制和 `/usr/bin/x-ui` 中文菜单一起换回官方版，跑 `./repatch.sh` 即可自动恢复。

## 官方更新后一键打补丁（repatch.sh）

```bash
./repatch.sh          # 自动：同版本→快路装回（~20s）；跨版本→全路重编（fetch tag→apply→npm install→build→deploy）
./repatch.sh --force  # 强制重编部署
./repatch.sh --cn     # 只恢复中文菜单
```

- 服务器版本 == 本地补丁基线、只是二进制被冲掉 → 装回 `/root/xui-patch/x-ui.bin`（校验 ELF + 接口 + 静态链接），失败自动回滚
- 服务器跨版本 → 备份 x-ui.db → 拉 tag → 新分支打补丁 → 按需 npm install → `build.sh --fe` → `deploy.sh --fe --no-build`，冲突时停下等人解
- 中文菜单源缓存在服务器 `/root/xui-ch/x-ui_CN.sh`（本机 `../x-ui_CN.sh`）
- `deploy.sh`：`--fe` 前端+Go、`--no-build` 跳过编译；上传走 gzip -1 流式管道，远端校验静态链接
- `push-dist.sh`：只改前端时走它，tar+gzip 传 dist 到 `/usr/local/x-ui/dist`，不重启不断流

## 补丁文件

| 文件 | 说明 |
|---|---|
| `xui-ch-panel-v3.13.0.patch` | 当前，v3.13.0 全量补丁（每日流量/证书页/网络监控/外置 dist/ops） |
| `xui-ch-panel-v3.12.0.patch` | 历史 v3.12.0 |
| `xui-ch-dailypage-v3.12.0.patch` | 历史 v3.12.0（仅每日流量） |

## 一键跨版本（repatch.sh）

```bash
cd 3x-ui            # 本地长期工作目录，含 _tools/go + _tools/zig + 暖 GOCACHE
./repatch.sh                      # 纯官方更新后：自动判断快路/全路，补回面板补丁 + 中文菜单
./repatch.sh --to v3.13.5 --dry-run   # 先只打分支（apply 旧基线补丁 + 自动解已知冲突），不编译不部署
./repatch.sh --to v3.13.5             # 一键跨版本：拉 tag → apply → npm install(按需) → build → deploy → 中文菜单
./repatch.sh --cn                 # 只恢复中文菜单
```

`auto-resolve-conflicts.py` 自动处理两类已知冲突（`go.mod` 依赖并集、`dist.go` 的 serveDistPage 签名取上游 + body 用 readDistPage），其余冲突会停下交人工。
