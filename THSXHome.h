//
//  THSXHome.h
//  首页改造：只留工具宫格 + 置底 + 行数可调
//

#import <UIKit/UIKit.h>

@interface THSXHome : NSObject

/// 首页精简总开关（默认开）
+ (BOOL)enabled;
+ (void)setEnabled:(BOOL)on;

/// 宫格行数（2~5，默认 3）
+ (NSInteger)rows;
+ (void)setRows:(NSInteger)rows;

/// 期望的最大格子数（5 列 × 行数），用于解除 maxGridCount 限制
+ (NSInteger)desiredMaxCells;

/// VC 出现时调用；只会对首页 VC 生效
+ (void)handleAppear:(UIViewController *)vc;

/// 立刻在当前首页上应用一次
+ (void)applyNow;

/// 还原首页原状（关闭精简时调用）
+ (void)restorePage;

/// 启动低频看护：首页出现/被系统重排后自动重新应用
+ (void)startWatching;

/// 诊断文本（宫格位置、item 数、布局参数）
+ (NSString *)diagnoseText;

@end
