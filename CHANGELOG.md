# 更新日志

只记**用户可见**的变化和踩过的坑。实现细节见 `docs/THSX-项目交接.md`。

---

## v1.19.2 (全面提速重构 + 直达持仓股/后台自动登录 + 分组永久置顶 + 行情秒隐藏)

**以 `clean` 版为日常主力构建（适配同花顺至尊版 12.19.00）**

- **全面去轮询（事件驱动重构）**：
  - 移除 `THSXStockBar`（`0.12s` + `1.0s`）、`THSXTab`（`0.8s`）、`THSXTools`（`1.5s`）、`THSXHQ`（`1.5s`）共 5 个常驻主线程定时器与全窗口扫描；
  - 改为精确 Hook `TabBarControllerEx` 布局与切页回调、`HXStockDetailBottomToolbarsView` 数据源（直接过滤「社区」「买期货」）；
  - `THSXWeb` 仅在行情 Tab 激活时启停巡检，在「自选」「交易」页实现**整个插件零常驻定时器、零视图树扫描**。
- **冷启动加速与交易直达**：
  - 启动首帧直达「自选」并自动点进「持仓股」；
  - 冷启动 `1.2s` 后在满足 `WtLoginUtil +canProcessAutoWtLogin` 时静默触发交易账户后台自动登录；
  - 长按「自选」升级为在「持仓股 ↔ 自选股」间智能切换；
  - 工具浮窗去除启动 `1.2s` 强行实例化整棵首页 VC 并常驻 60 秒的逻辑，改为纯数据层按需预热（`HXFeedAppManagerDataService` / `HXFeedAppCloudCacheManager` / `HXFeedAppCloudStoreService`），仅长按且缓存为空时才兜底。
- **宿主提速模块 `THSXSpeed`**（开关 `Documents/THSX/speed.txt`，默认 `ad`+`preload`+`apm`+`autologin` 全开）：
  - 跳过开屏广告（`HXKaiPingAdManager`）、屏蔽切交易 Tab 拉广告、首页大图与分时广告；
  - 拦截隐藏首页的 `HXHomePagePreLoadRequest` 预加载；
  - 停用 `HXAPMHangMonitor` 主线程卡顿抓栈、`HXAPMEventMonitor` 及广告日志上报。
- **行情页秒隐藏**：
  - `WKWebView` 初始化注入 `AtDocumentStart` 级 `WKUserScript`（仅对 `hqMarket` 生效，首帧绘制前即隐藏 H5 功能宫格），JS 侧以防抖 `MutationObserver` 替代 `1.5s` 全量 `setInterval`；
  - Hook `MarketEssentialsDSL`（`initWithContext:node:` / `onDSLPageAppeared` / `onDSLPageRefreshed:`）当帧立即隐藏「晚间复盘/收盘点评」并收拢宿主 cell 高度。
- **左侧分组抽屉永久置顶（`THSXGroupDrawer`）**：
  - 长按分组进入编辑态后，在原生「置顶」按钮旁并列新增图钉按钮（橙红实心 = 已永久置顶），点击即时写入 `Documents/THSX/pin-groups.txt` 并调用 `refreshLocalWatchlistGroups` 刷新；
  - Hook `HXWatchlistGroupProvider` / `HXWatchlistGroupsUGC*Impl` / `HXWatchlistGroupsListenerManager`，自选分组与动态分组均可永久置顶，不污染云端数据。
- **CI 优化**：默认推送仅构建 `clean` 版，按需触发 `diag` 版，并开启 `concurrency` 自动取消旧排队任务。

## v1.17.0 (板块指数详情页底栏去按钮 + 详情页底部空白根因修复)

**两个壳同步生效**

- 板块指数详情页的底栏是另一套结构：`HXStockDetailBottomToolbarsView` 里的 `UICollectionView`（格子 `HXBottomToolbarCell` / `HXBottomToolbarAnimationCell`，按钮是 `UILabel` 而不是老的 `UIButton`）。之前只处理老结构，所以这套底栏上的「社区」「买期货」还在。
- `THSXStockBar` 新增对新结构的处理：按标题隐藏「社区」「买期货」格子，剩余格子（买指数 / 加自选 / 功能等）按底栏宽度均分，格内图标和标题同步重新居中；格子被 App 复用成别的按钮时自动恢复显示，不会误伤。
- 老结构（股票详情页的 `UIButton` 底栏）逻辑原样保留。
- **详情页底部偶发空白根因**：`THSXTab` 为了避开透明主底栏，每 0.8s 给 tab 页面里所有高滚动容器补 `contentInset.bottom = 83`。详情页（pushed 在 nav 栈里）也在这个遍历范围内，其中外层横滑分页容器 `HXCollectionBaseView`（80 页股票横滑）被塞了 83pt 底边距；App 的布局把整屏高的 cell 在「bounds 高 − 83 = 849」的可视区里垂直居中，于是整页上移 83/2 ≈ 42pt（现场实测底栏容器从 y=854 变 y=812、距屏底 76pt、底部露出 42pt 白色空白）。
- 修复：导航栈 push 了子页面时不再给这棵视图树补主底栏余量（这些页面 App 本来就会隐藏主底栏）；另外 `applyBottomInsetIn` 跳过横向翻页容器（内容比 bounds 宽，或 `UICollectionViewFlowLayout.scrollDirection == Horizontal`）。
- 版本号 1.17.0。

## v1.16.0 (diag 新增详情页底部空白探针)

**只动诊断包；clean 版行为不变**

- 新增 `THSXDetailProbe`（仅 diag 编译）：窗口里出现「下单」按钮即视为在股票详情页，每 0.8 秒把当前详情页布局全貌覆盖写到 `Documents/THSX/detail-live.txt`（窗口/安全区、VC 链、主底栏 `tabView` 是否仍覆盖底部、详情底栏行及外层 frame、距屏底 gap、底部 130pt 视图清单、homebar 中心 hitTest 命中链、所有滚动视图 inset）。
- 一旦命中可疑（透明底栏仍压着底部 / 底栏距屏底 >45pt / 滚动视图 `contentInset.bottom ≥ 60`），立刻落一份 `detail-gap-<时间>.txt` 留档，不用手点。
- 诊断面板第二行加「详情探测」按钮（行布局改为按按钮数等分），随时可手动导出当前详情页布局。
- 用途：排查「偶发点进详情页时底栏下方（homebar 位置）出现空白、内容被挤压」。等现场文件回来后再改功能代码。

## v1.15.1-clean

**功能包回归「零诊断」**

- 1.15.0 往功能包里塞的 `report` 取证出口撤掉了（`stateReport` / `checkReportTrigger` 及其 15 秒轮询检查全部删除）。
- 顺带把仍在功能包里编译的诊断脚手架全部收回 `#if THSX_DIAG`：`idleDump` 状态摘要、安装记录 `gInstallNotes`、塌陷计数 `gCollapseRuns` / `gHeaderCutH`、稳态计数 `gFullRuns` / `gBeats` / `gSkips`；启动日志也不再打印编译时间戳。
- 结果：功能包只做三件事——隐藏点评卡、把 header 收到 243pt、把 H5 的 `#iosHead` 改到同样高度。不写任何日志文件、不抓 DOM、不导出报告。要取证请换装 diag 包。

## v1.15.0-clean

**工程修复**

- **性能**：股票详情页底栏的巡检原来每 1 秒在整棵视图树里找「社区」按钮，不管你在哪个页面。改成先判断「上次找到的那条底栏是否仍是最上层可见」（用 `hitTest`，避免详情页 A 被 B 压住时误判），是就直接重排、不再遍历。页面切换本来就有 `viewDidAppear` / `viewDidLayoutSubviews` 的 hook 兜着。
- **内存**：首页预热用的 VC 原来是永久强引用，等于它整棵视图树常驻。现在 60 秒后释放（数据早已进 App 自己的缓存管理器）。
- 版本号统一到 `THSXCore.h`，修掉日志里写死的 `1.10.1 loaded`。
- 文案修正：工具浮窗是**长按「行情」格**触发（长按「自选」格进持仓股），之前 README 写成「长按底栏」。

## v1.14.0-clean

**稳态早退：页面没变化时不再每 2 秒往 Web 里灌注 JS**

- 之前：每 2s 对所有 webview 执行注入脚本 + 对主 webview 改 `#iosHead` 高度，不管页面有没有变化。
- 现在：先做纯原生的状态比对（主 webview 是否同一个 / webview 数量 / 目标高度 / 原生这轮有没有动过视图 / 配置有没有改）。全部没变 → 一次跨进程调用都不发；每 3 轮（≈6s）发一条极轻的心跳，只校验「注入标记还在不在、`#iosHead` 有没有被页面抢回去」，异常就在下一轮恢复全量注入。
- 原生侧检查**没有减少**（仍是每 2s 一次）。那是微秒级的内存操作，不能省 —— App 把 cell 高度改回 364 时得有人管。
- 大致效果：停在行情页不动时，跨进程 JS 调用从「每分钟 30 次」降到「每分钟 10 次轻量心跳」，而宫格清理靠页面内自带的 1.5s 自愈继续生效。
- 诊断新增第 7d 节：稳态状态 + 全量注入 / 心跳 / 静默轮数，可直接看出有没有省下来。

## v1.13.1-clean

- 功能版不再每 6 秒抓一次 H5 DOM 快照写盘（`Documents/THSX/hq-dom.txt`）。这是诊断期的取证代码，之前没有用编译开关隔离，功能版也在跑全树遍历 + 文件写入。现在只有诊断版编译这段。
- 行为与外观无变化，纯减少后台开销。

## v1.13.0-clean

**行情页瘦身完成后的清理版（代码基线）**

- 删掉全部被实测证伪的代码：旧点评卡 `HXHQMarketReviewCard` 的 8 个 hook、功能宫格 `HXHQHUFunctions*` 的 hook、`MarketEssentialsDSL` 的 `-sizeThatFits:` 压 0 与 `-layoutSubviews`、`NSJSONSerialization` 拦截与空 flex 塌陷、以及只为它们服务的 hook 工具函数和 `dsl_node`/`ivar` 取证。
- `THSXHQ` 变成**纯巡检**：不 hook App 任何方法，只做三件事 —— 隐藏点评卡视图、把 header 收到 243pt、让 `THSXWeb` 把 `#iosHead` 改成 729px。
- 配置归位：`hq-clean.txt` 只认 `review`；宫格开关归 `h5-clean.txt` 的 `grid`（老配置里的 `functions` 仍兼容）。
- 体积：clean 46.7KB → 41.6KB，diag 104.6KB → 96.1KB；`THSXHQ.m` 1144 → 579 行。

## v1.12.0-clean

**行情页「卡片没了但留一截空白」的最终解**

- 找到真凶：H5 页顶 `div#iosHead` 占位 1092px（= 364pt）和宿主 header cell 364pt 都没收，而原生卡只画到 243pt（72 状态卡 + 101 指数 + 70 资金分布），中间 121pt 就是空白。
- 改法：原生侧把 host cell 及同高外层 UIView 收到 243pt（只在定时器里改，绝不在 layout 回调里改），H5 侧同步把 `#iosHead` 改成 243×3=729px。
- 诊断新增第 7c 节：塌陷执行次数 / 原始高度 / 目标高度 / 当前是否已对齐。

## v1.11.0-clean

- 点评卡节点摘掉后仍留 113pt：JSON 里只摘了 `Essentials` 子节点，外层 `flex` 容器（`className: p-1`、`style.height = 113` = 97 + 4 + 12 padding）还在。子节点被摘空后，把整个空 flex 节点一并丢弃。
- 结论：**高度是子节点求和，别去改 frame**。

## v1.10.1-clean

- 紧急修复 v1.10.0 启动即崩（看门狗 SIGKILL）。原因：给 Swift 类挂它自己没重写的 `-layoutSubviews`，实际把 `-[UIView layoutSubviews]` 全局替换了，每个视图都进钩子、钩子里又改 frame → 无限递归。
- 修法：`THSXMethodIsOwn` 拒绝替换继承方法 + `class_addMethod` 只给本类加覆写；钩子里只 `hidden` 不改 frame；新增 `Documents/THSX/disable` 全局急停。

## v1.10.0-clean

- 点评卡改从 DSL 数据层移除（拦 `NSJSONSerialization` 摘掉 `Essentials` 节点），视图层 hide + 压 0 退为兜底。
- ⚠️ 这一版会崩机，请勿使用，见 v1.10.1。

## v1.9.1-clean

- H5 注入改为**多容器命中**：按栏目名文字 `contains` 找 6 个入口，每个各自上溯找到卡片容器后全部隐藏（之前只藏了 `#applications` 一个节点，可见的是另一份副本）。
- DOM 探测加 `elementFromPoint` 屏幕取样、section 子节点、`#applications` 清单。

## v1.9.0-clean

- **定性：行情页是 H5 混合页**（`HXCWKWebView` 加载 `localhost:8088/hxapp/hqMarket/index.html`）。新增 `THSXWeb`，注入 JS 删除功能宫格。
- 宫格从这里开始可以删掉。

## v1.8.0-clean

- 行情扫描改全量版：App 版本 / 运行时段 / 关键字类名 / 文字锚点 + 祖先链 / 滚动容器 / H5 检测 / 类名直方图。
- 扫描证明 v1.7.0 那些类在运行时**零实例**。

## v1.7.0-clean

- 首次尝试：hook 静态索引里的 `HXHQMarketReviewCard` / `HXHQHUFunctions*`，高度压 0 + 隐藏 + 不请求。
- ❌ 用户实测完全无效。教训：**静态索引里有的类不等于运行时会渲染，不能按类名猜**。

---

## v1.6.0-clean（已发布稳定版）

- 底栏只留「行情 / 自选 / 交易」且全透明、默认进自选、长按底栏呼出工具宫格浮窗、长按自选进持仓股。
- 股票详情页底栏隐藏「社区」并三等分。
