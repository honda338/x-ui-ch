# 面板补丁：每日流量页 + 屏蔽赞助商

基于官方 [MHSanaei/3x-ui](https://github.com/MHSanaei/3x-ui) **v3.12.0** 的前端/后端补丁，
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
git clone --depth 1 --branch v3.12.0 https://github.com/MHSanaei/3x-ui.git 3x-ui
cd 3x-ui
git apply /path/to/xui-ch-dailypage-v3.12.0.patch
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

注意 `x-ui update` 会把二进制换回官方版，每日流量菜单随之消失，需要重新部署。
