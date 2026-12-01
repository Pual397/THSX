# THSX —— 同花顺至尊版 诊断/裁剪插件

目标 App：`同花顺至尊版`（Bundle ID `cn.com.10jqka.iHexinFee`，可执行文件 `EQHexinFee`，分析版本 12.18.00）。

当前 **0.2.0 = 诊断版 + 安全旁路**：不裁剪界面，只负责把现场打印出来。

## 装好之后怎么用

1. 打开同花顺至尊版，右侧出现半透明圆形悬浮球 **「抓」**（可拖动，位置会记住）。
2. 出现想分析的界面时：
   - **长按悬浮球 0.6 秒** → 直接抓全量现场，写文件并复制到剪贴板（最快路径）。
   - **点一下悬浮球** → 诊断面板：

| 按钮 | 作用 |
|---|---|
| 抓现场 | 窗口 + VC 链 + 底栏 + 完整视图层级 + 最近 120 条事件 |
| 只抓底栏 | 只导底栏相关结构（输出小，适合直接粘贴） |
| 底栏诊断 | `TabBarControllerEx` 内部状态：`hx_customTabBarActive`、`getItems`、`viewControllers`、`_tabView` / `_hxCustomTabBar` 子树 |
| 类结构 | 按关键字 dump 类的方法/ivar（默认 `TabBar`） |

3. 抓完内容自动进剪贴板，直接粘贴即可。导出文件在 App 容器 `Documents/THSX/*.txt`。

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
- [ ] 底栏裁剪：只保留「首页 / 行情 / 自选 / 交易」
- [ ] 其它界面元素（按用户逐条描述）
