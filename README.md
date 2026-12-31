# THSX —— 同花顺至尊版 精简插件（roothide）

目标 App：`同花顺至尊版`（Bundle ID `cn.com.10jqka.iHexinFee`，可执行 `EQHexinFee`，当前分析版本 12.19.00）。

当前版本 **1.18.0**：底栏精简 + 首帧直达自选 + 工具浮窗按需预热 + 详情页底栏零轮询 + 行情页瘦身 + 宿主提速。两个壳同源（`shared/` 单一实现）：

| 壳 | 说明 |
|---|---|
| `clean` | 日常使用，无诊断面板 |
| `diag` | 在 clean 的基础上加悬浮球「抓」+ 诊断面板（抓现场 / 行情扫描 / H5 DOM 等） |

## 功能一览

**底栏**
- 白名单默认 `行情 / 自选 / 交易`，可用 `Documents/THSX/keep-tabs.txt` 覆盖（每行一个标题）。
- 不裁 `viewControllers`（会打乱 App 内部下标，交易页曾因此崩溃），只隐藏格子。
- 底栏全透明；越界 `setSelectedIndex:` 一律忽略，避免跳转崩白屏。
- **长按「行情」格 0.4s** 弹出自带工具宫格浮窗（用 App 自己的 `HXHomePageGridViewController`，点图标走原生跳转）；长按「自选」格直接进持仓股。

**股票 / 板块指数详情页**
- 底栏隐藏「社区」「买期货」并均分剩余按钮（同时覆盖老的 `UIButton` 底栏和新的 `HXStockDetailBottomToolbarsView` 集合底栏）；另有 `Documents/THSX/` 下若干开关（见交接文档第 6 节）。

**行情页**（重点，改过很多轮）
- 顶部「选股 / 打新日历 / ETF基金 / 同花顺热榜 / 大盘回顾 / 北交所」宫格：**纯 H5 DOM**，由 `THSXWeb` 注入 JS 按文字锚点隐藏（`display:none !important` + 1.5s 重试）。
- 「收盘点评 / 午评」卡：原生 DSL 组件 `HXHQMarketEssentials.MarketEssentialsDSL`。它读不到高度、删 JSON 节点也无效——
  真正占地方的是**宿主 cell 高度**和**H5 页顶占位 `div#iosHead`**，两者都按 header 高度 364pt 留白，而卡只画到 243pt。
  做法：`THSXHQCollapseHeader()` 把 cell（及同高外层）切到 243，`THSXWeb` 同时把 `#iosHead` 改成 243×缩放 px，两边一起收。

**安全检测旁路**：`hx_isJailbroken` / `checkAppEnvironment` / `safeExit` / `UMSAgent +isJailbroken`。

## 开关（App 沙盒 `Documents/THSX/`）

| 文件 | 作用 |
|---|---|
| `hq-clean.txt` | 行情页点评卡：写 `review` 清理；不存在也默认清；写 `off` 或空文件 = 原样 |
| `h5-clean.txt` | H5 宫格：`grid`（默认）/ `off`（只探测不删） |
| `keep-tabs.txt` | 底栏白名单 |
| `theme.txt` | 强制日夜（`light` / `dark`），不写则按背景亮度猜 |
| `speed.txt` | 宿主提速：默认（文件不存在）`ad`+`preload`+`apm` 全开；可按行选配，写 `off` 或空文件 = 关闭 |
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

产物 artifact：`THSX-roothide`（诊断版）、`THSX-clean-roothide`（功能版）。

## 目录

```
shared/    唯一实现（两个壳共用）
clean/     功能版壳（Tweak.xm + Makefile + control）
diag/      诊断版壳（另含 THSXPanel / THSXDiag）
tools/     sync.sh（shared → 各壳 Shared）
```

## 计划

- [x] 底栏裁剪 / 工具浮窗 / 详情页底栏
- [x] 行情页 H5 宫格清理
- [x] 行情页点评卡区域清理（cell + H5 占位一起收）
- [ ] 行情页其它模块按需增删（等需求）
