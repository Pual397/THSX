//
//  THSXTools.h
//  长按底栏 → 底部浮窗呼出工具宫格
//

#import <UIKit/UIKit.h>

@interface THSXTools : NSObject

/// 确保底栏上的长按手势已安装（可重复调用）
+ (void)ensureGestureInstalled;

/// 显示 / 隐藏工具浮窗
+ (void)show;
+ (void)hide;

/// 启动低频看护：保证底栏长按手势始终装得上
+ (void)startWatching;

/// 后台预热首页 VC，把"我的应用"数据灌进 HXFeedAppCloudCacheManager
+ (void)warmUpHomeData;

/// 工具浮窗/宫格数据链诊断（一次性打印所有关键字段）
+ (NSString *)diagnoseText;

/// 底栏高度（用于把浮窗抬到底栏上方）
+ (CGFloat)tabBarHeight;

/// 跳到自选页的「持仓股」分组
+ (void)jumpToHoldings;

@end
