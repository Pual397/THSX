# THSX —— 同花顺至尊版 诊断/裁剪插件

目标 App：`同花顺至尊版`（Bundle ID `cn.com.10jqka.iHexinFee`，可执行文件 `EQHexinFee`，当前分析版本 12.18.00）。

当前版本 **0.1.0 = 纯诊断版**：不改任何业务逻辑，只负责"把现场打印出来"。

## 装好之后怎么用

1. 打开同花顺至尊版，右上角会出现一个半透明圆形悬浮球 **「抓」**（可拖动，位置会记住）。
2. 出现想分析的界面时：
   - **长按悬浮球 0.6 秒** → 直接抓全量现场，写入文件并复制到剪贴板（最快路径）。
   - 或 **点一下悬浮球** → 打开诊断面板，选：
     - **抓现场**：窗口 + VC 链 + 底栏相关 + 完整视图层级 + 最近 120 条事件
     - **只抓底栏**：只导底栏相关结构（输出小，适合直接粘贴）
     - **类结构**：按输入框的关键字 dump 类的方法/ivar（默认 `TabBar`）
3. 抓完内容自动进剪贴板，直接粘给我即可。

导出文件位置：App 容器 `Documents/THSX/*.txt`（Filza 可看，同时 NSLog 里有路径）。

## 抓现场里都有什么

- `--- 窗口 ---`：所有 app 窗口、层级、rootVC
- `--- VC 链 ---`：root → presented → nav.visible → tab.selected → children
- `--- 底栏相关 ---`：`UITabBarController` 的每个 vc/`tabBarItem`，以及**类名像底栏的自定义视图**（`*TabBar*`/`*TabItem*`/`*BottomMenu*`）的子树与文案
- `--- 视图层级 ---`：类名 + frame + hidden + alpha + text/title/placeholder/accessibility
- `--- 事件流 ---`：VC 生命周期、tab 切换、tabBar items 设置、window 变化

## 已经在 hook 什么（只读）

`UIViewController.viewDidAppear/viewDidDisappear`、`UINavigationController.push/setViewControllers`、
`UITabBarController.setViewControllers/setSelectedIndex/setSelectedViewController`、
`UITabBar.setItems:/setSelectedItem:`、`UIWindow.setRootViewController:/makeKeyAndVisible`。

## 构建

GitHub Actions，macOS runner + roothide theos：

```
make clean package FINALPACKAGE=1 SCHEME=roothide
```

产物 artifact 名 `THSX-roothide`（诊断版不发 Release）。

## 现状与计划

- [x] 0.1.0 可注入 + 抓界面元素
- [ ] 底栏裁剪：只保留「首页 / 行情 / 自选 / 交易」
- [ ] 其它界面元素（等用户逐条描述）
