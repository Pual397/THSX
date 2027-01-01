# THSX —— 同花顺至尊版 精简插件（roothide）

目标 App：`同花顺至尊版`（Bundle ID `cn.com.10jqka.iHexinFee`，可执行 `EQHexinFee`，当前分析版本 12.19.00）。

当前版本 **1.19.2**：底栏精简 + 冷启动直达持仓股与后台交易自动登录 + 分组抽屉永久置顶 + 工具浮窗按需预热 + 详情页底栏零轮询 + 行情页秒隐藏 + 宿主提速。两个壳同源（`shared/` 单一实现）：

| 壳 | 说明 |
|---|---|
| `clean` | 日常使用，无诊断面板 |
| `diag` | 在 clean 的基础上加悬浮球「抓」+ 诊断面板（抓现场 / 行情扫描 / H5 DOM 等） |

## 功能一览

**底栏**
- 白名单默认 `行情 / 自选 / 交易`，可用 `Documents/THSX/keep-tabs.txt` 覆盖（每行一个标题）。
- 不裁 `viewControllers`（会打乱 App 内部下标，交易页曾因此崩溃），只隐藏格子。
- 底栏全透明；越界 `setSelectedIndex:` 一律忽略，避免跳转崩白屏。
- **长按「行情」格 0.4s** 弹出自带工具宫格浮窗（用 App 自己的 `HXHomePageGridViewController`，纯数据层按需预热，不实例化整棵首页 VC）；
- **长按「自选」格 0.4s** 在「持仓股 ↔ 自选股」间智能切换（不在持仓股时进持仓股，已在持仓股时跳回自选股）。
- **冷启动直达持仓股 + 后台自动登录**：打开 App 首帧直达「自选」并自动点进「持仓股」，同时在允许静默自动登录时后台触发 `WtLoginUtil` 交易账户自动登录。

**左侧分组抽屉（自选分组 / 动态分组永久置顶）**
- 长按任意分组进入编辑界面后，在原生「置顶」按钮旁并列新增 **图钉按钮**（橙红实心 = 已永久置顶，灰色空心 = 未置顶）。
- Hook 底层 `HXWatchlistGroupProvider` / `HXWatchlistGroupsUGC*Impl` / `HXWatchlistGroupsListenerManager`，置顶分组自动排在最前面并带 `📌` 标记，重启 App 与云端同步不丢失（不污染原版云端数据）。

**股票 / 板块指数详情页**
- 底栏隐藏「社区」「买期货」并均分剩余按钮（数据源层 `HXStockDetailBottomToolbarsView` 直接过滤 + 事件驱动布局，零常驻定时器）。

**行情页**（秒隐藏 + 非行情页零扫描）
- 顶部「选股 / 打新日历 / ETF基金 / 同花顺热榜 / 大盘回顾 / 北交所」宫格：`WKWebView` 初始化时注入 `AtDocumentStart` 级 `WKUserScript`（首帧绘制前即隐藏，仅对 `hqMarket` 生效）+ 防抖 `MutationObserver`。
- 「收盘点评 / 午评 / 晚间复盘」卡：Hook `MarketEssentialsDSL`（`initWithContext:node:` / `onDSLPageAppeared` / `onDSLPageRefreshed:`）当帧立即隐藏并收拢宿主 cell 与 `#iosHead` 高度。
- 仅在行情 Tab 激活时运行巡检，切回「自选」「交易」后插件**零常驻定时器、零视图树扫描**。

**宿主提速（`THSXSpeed`）**
- 跳过开屏广告（`HXKaiPingAdManager`）、拦截切交易 Tab 拉广告、拦截首页大图与分时广告；
- 拦截隐藏「首页」的预加载请求（`HXHomePagePreLoadRequest`）；
- 关闭主线程卡顿抓栈（`HXAPMHangMonitor`）、冗余性能事件与广告埋点上报。

**安全检测旁路**：`hx_isJailbroken` / `checkAppEnvironment` / `safeExit` / `UMSAgent +isJailbroken`。

## 开关（App 沙盒 `Documents/THSX/`）

| 文件 | 作用 |
|---|---|
| `hq-clean.txt` | 行情页点评卡：写 `review` 清理；不存在也默认清；写 `off` 或空文件 = 原样 |
| `h5-clean.txt` | H5 宫格：`grid`（默认）/ `off`（只探测不删） |
| `keep-tabs.txt` | 底栏白名单 |
| `pin-groups.txt` | 永久置顶分组名（每行一个，也可在编辑态点图钉自动维护） |
| `theme.txt` | 强制日夜（`light` / `dark`），不写则按背景亮度猜 |
| `speed.txt` | 宿主提速：默认（文件不存在）`ad`+`preload`+`apm`+`autologin` 全开；可按行选配，写 `off` 或空文件 = 关闭 |
| `disable` | **急停**：文件存在时所有模块都不启用（救砖用） |

**功能版（clean）不含任何取证代码**：越狱检测里能看到的文件读写只有配置开关本身，不写日志文件、不抓 DOM、不导出报告。

## 排障

1. 现象不对 → 换装 `diag` 包，长按「行情」弹浮窗后点面板里的「行情扫描」，把生成的扫描文件取出来。
2. 装坏了进不去 App → 在 `Documents/THSX/` 建 `disable`，重启 App 即全模块停用，不用卸载。

## 构建

GitHub Actions（macOS runner + roothide theos），构建脚本会先 `sh tools/sync.sh` 把 `shared/` 同步到两个壳的 `Shared/`：

```
make clean package FINALPACKAGE=1 SCHEME=roothide
```

产物 artifact：`THSX-clean-roothide`（功能版，每次推送默认构建）、`THSX-roothide`（诊断版，仅手动勾选 `build_diag` 或提交信息含 `[diag]` 时构建）。

## 目录

```
shared/    唯一实现（两个壳共用）
clean/     功能版壳（Tweak.xm + Makefile + control）
diag/      诊断版壳（另含 THSXPanel / THSXDiag）
tools/     sync.sh（shared → 各壳 Shared）
```

## 计划

- [x] 底栏裁剪 / 工具浮窗 / 详情页底栏（全事件驱动零轮询）
- [x] 冷启动直达持仓股 + 后台交易账户自动登录 + 宿主提速（去开屏/广告/卡顿监控）
- [x] 左侧分组抽屉编辑态图钉永久置顶
- [x] 行情页 H5 宫格与点评卡秒隐藏（非行情页零扫描）
- [ ] 行情页其它模块按需增删（等需求）
