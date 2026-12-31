//
//  THSXTools.h
//  长按底栏：行情 → 工具宫格浮窗；自选 → 持仓股
//

#import <UIKit/UIKit.h>

@interface THSXTools : NSObject

/// 安装底栏长按手势 + 轻量宫格数据预热（可重复调用）
+ (void)startWatching;

/// 事件驱动入口：由 TabBarControllerEx 布局回调直接安装长按手势（零轮询）
+ (void)ensureGestureInstalledOnTabController:(UIViewController *)tabVC;

+ (void)show;
+ (void)hide;
+ (void)jumpToHoldings;
+ (void)toggleHoldingsOrZiXuanGu;
+ (void)jumpToHoldingsOnLaunch;
+ (void)triggerBackgroundTradeAutoLogin;
+ (CGFloat)tabBarHeight;

#if THSX_DIAG
/// 诊断包专用：工具浮窗 / 宫格的数据链 dump
+ (NSString *)diagnoseText;
#endif

@end
