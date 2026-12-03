//
//  THSXTools.h
//  长按底栏：行情 → 工具宫格浮窗；自选 → 持仓股
//

#import <UIKit/UIKit.h>

@interface THSXTools : NSObject

/// 安装底栏长按手势 + 预热宫格数据（可重复调用）
+ (void)startWatching;

+ (void)show;
+ (void)hide;
+ (void)jumpToHoldings;
+ (CGFloat)tabBarHeight;

#if THSX_DIAG
/// 诊断包专用：工具浮窗 / 宫格的数据链 dump
+ (NSString *)diagnoseText;
#endif

@end
