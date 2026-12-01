# THSX —— 同花顺至尊版 诊断/裁剪插件

目标 App：`同花顺至尊版`（Bundle ID `cn.com.10jqka.iHexinFee`，可执行文件 `EQHexinFee`，分析版本 12.18.00）。

当前 **0.8.0 = 底栏只留行情/自选/交易 + 长按底栏呼出工具宫格浮窗 + 诊断/分享**。

## 底栏与工具浮窗（0.8.0）

- 底栏白名单默认改成 `行情 / 自选 / 交易`（首页整页不再进入视图树，首页那些浮动栏、推荐流自然不会出现）。
  想改回可编辑 `Documents/THSX/keep-tabs.txt`（每行一个标题）。
- **长按底栏 0.4 秒** → 底部浮窗弹出自带的工具宫格：
  - 浮窗里是 App 自己的 `_TtC6HXGrid28HXHomePageGridViewController`（`initWithUserType:1`），
    点图标走 App 原生跳转，数据也来自 App 自己的缓存；
  - 点宫格里的图标后浮窗自动收起（0.25s 后），让跳转页面露出来；
  - 点浮窗外或再长按可关闭。
- 面板第二行有「工具浮窗」按钮，方便测试。

## 首页改造（0.5~0.7 遗留，0.8 起首页默认不显示）

- 隐藏导航条/兄弟视图 + `contentInset` 把宫格推到底部（不搬 view，避免和 App 布局打架）。
- 「只能两栏」的深层限制：`HXFeedAppCloudCacheManager -setMaxGridCount:`（`_maxGridCount`），
  hook 后上限 = `5 × 行数`；但账号里实际只有 9 个工具 + 应用商店，所以行数会自动收敛。
- 「首页✓」开关：关掉会还原原来的首页布局（宫格搬回原位）。
- 低频看护（每 1.5s 一次，只在首页存在时动作）：App 重新布局后自动再摆一次。


## 底栏裁剪（本版生效）

目标：底栏只留 **首页 / 行情 / 自选 / 交易**。

- 裁剪点：`-[AMUITabFm createViewControllerForTab]` 返回的 VC 数组（tab 数量的唯一来源），
  外加 `-[TabBarControllerEx getItems]` 作为展示层兜底。
- 按 `tabBarItem.title` 匹配白名单；**命中 < 2 个或没有变化就原样返回**（绝不把底栏裁空）。
- 越界保护：`-setSelectedIndex:` / `-hx_selectTabAtIndex:` 收到超出 `viewControllers.count` 的索引时忽略并记日志，
  避免删 tab 后业务方按老索引跳转导致崩溃/白屏。
- 白名单可用 `Documents/THSX/keep-tabs.txt` 覆盖（每行一个标题，`#` 注释；「底栏诊断」会自动生成带当前标题的模板）。
  没有该文件或全是注释时，用内置的 `首页/行情/自选/交易`。
- 每次裁剪都会在事件流里留一条 `TAB 裁剪[...]：N -> M ...` 或 `TAB 裁剪跳过[...]`，方便判断命中情况。

## 装好之后怎么用

1. 打开同花顺至尊版，右侧出现半透明圆形悬浮球 **「抓」**（可拖动，位置会记住）。
2. 出现想分析的界面时：
   - **长按悬浮球 0.6 秒** → 抓全量现场，写文件并**自动弹出分享菜单**（AirDrop / 存到「文件」/ 发微信）。
   - **点一下悬浮球** → 诊断面板：

| 按钮 | 作用 |
|---|---|
| 抓现场 | 窗口 + VC 链 + 底栏 + 完整视图层级 + 最近 120 条事件 |
| 只抓底栏 | 只导底栏相关结构（输出小） |
| 底栏诊断 | `TabBarControllerEx` 内部状态 + `-_tabView` / `_hxCustomTabBar` 子树，并生成 `keep-tabs.txt` 模板 |
| 类结构 | 按关键字 dump 类的方法/ivar（默认 `TabBar`） |
| 分享 | 把最近一次抓取的文件重新弹分享菜单 |
| 复制 / 清空事件 / 关闭 | — |

3. 抓取动作一律：写 `Documents/THSX/<name>-<时间戳>.txt` → 复制到剪贴板 → **自动弹分享菜单**。

## 12.18.00 的底栏结构（静态分析结论）

- 底栏是 `TabBarControllerEx : UITabBarController`，由 `AMUITabFm` 创建持有（`_mainTabBar`）。
- tab 数量 = `viewControllers` 个数（自定义模式下为 `hxBusinessTabs`），
  标题/图标来自每个 VC 的 `tabBarItem`（`HXTabBarItem`）。
  唯一 item 出口：`-[TabBarControllerEx getItems]`（调用方只有 `updateTabbar` / `tabView` / `hx_buildCustomTabItems`）。
- VC 数组来自 `-[AMUITabFm createViewControllerForTab]`（调用方只有 `createBaseUi` 与 `refreshTabbarViewControllers`）。
- 两套自绘底栏：旧 `TabBarViewEx`/`TabBarItemViewEx`，新 `HXCustomTabBar`，由 `-hx_customTabBarActive` 切换。

## 安全检测（本版已旁路）

- `SecuritySDKManager` 的**实例检测与 `-safeExit` 在本 build 里是空实现**（`ret`），
  `+checkAppEnvironment` 的返回值在两个调用点都被丢弃 → 不会因为越狱/注入被踢。
- 真正会影响使用的是 `UIDevice(info) -hx_isJailbroken`（登录 `HULoginPopView`、交易加账户 `HUTradeAddAccountVC`），
  本版统一 hook 成 `NO`。
- 另外把 `+checkAppEnvironment`（返回 NO）、两处 `-safeExit`、`UMSAgent +isJailbroken` 一并旁路。

## 构建

GitHub Actions，macOS runner + roothide theos：

```
make clean package FINALPACKAGE=1 SCHEME=roothide
```

产物 artifact 名 `THSX-roothide`（诊断版不发 Release）。

## 计划

- [x] 0.1.0 可注入 + 抓界面元素
- [x] 0.2.0 底栏专项诊断 + 登录越狱检测旁路
- [x] 0.3.0 底栏裁剪：只保留「首页 / 行情 / 自选 / 交易」
- [x] 0.4.0 抓取后直接分享文件
- [x] 0.5.0 首页只留工具宫格 + 置底 + 行数可调
- [ ] 宫格上方的空白区域内容（待定）
- [ ] 其它界面元素（按用户逐条描述）
