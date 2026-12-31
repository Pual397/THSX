//
//  THSXWeb.h
//  行情页（H5）清理：行情页中间那块是 WKWebView 里的 Web 页面
//  （localhost:8088/hxapp/hqMarket/index.html），「选股 / 打新日历 / ETF基金 / 热榜…」
//  这一排宫格是纯 DOM，原生视图树里没有任何节点 —— 只能注入 JS 处理。
//
//  开关：Documents/THSX/h5-clean.txt
//    grid  = 去掉功能宫格（默认，文件不存在时也生效）
//    off   = 只探测不删（用于对比 / 排错）
//

#import <UIKit/UIKit.h>

@interface THSXWeb : NSObject

/// 当前生效的 H5 清理块（缓存 2s）
+ (NSArray<NSString *> *)cleanTokens;
+ (BOOL)shouldClean:(NSString *)block;

/// 启动巡检（按当前是否在行情页自动启停，非行情页零唤醒）
+ (void)startWatching;

/// Tab 切换通知：进入行情页时启动巡检，离开行情页时立即停掉定时器
+ (void)setHQActive:(BOOL)active;

/// 根据当前 Tab 状态自动同步启停（可安全在任意切页/布局回调里调用）
+ (void)syncWithCurrentTab;

/// 在 WKWebView 初始化时注入 DocumentStart 级 UserScript（行情 H5 首帧绘制前秒隐藏宫格）
+ (void)installEarlyScriptOnConfig:(id)configuration;

#if THSX_DIAG
/// 稳态早退的状态与计数（全量注入 / 心跳 / 静默轮数）
+ (NSString *)idleDump;
/// 最近一次抓到的 DOM 结构（JSON 文本，给「行情扫描」用）
+ (NSString *)lastDOMDump;
/// 原生「收盘点评」卡（HXHQMarketEssentials.MarketEssentialsDSL）的类/方法/宿主信息
+ (NSString *)nativeDump;
#endif

@end
