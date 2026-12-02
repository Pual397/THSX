//
//  THSXHQ.h
//  行情页清理（快捷入口那一排 / 晚间复盘卡片）+ 默认自选页
//

#import <UIKit/UIKit.h>

@interface THSXHQ : NSObject

/// 启动低频看护：行情页渲染出来后隐藏指定卡片；启动后把默认页切到自选
+ (void)startWatching;

/// 立刻清理一次（调试用）
+ (void)cleanNow;

/// 只隐藏底栏里不在白名单的格子视图（VC 数组保持原样，避免下标错位）
+ (void)applyTabBarItemVisibility;

/// 底栏外观：Documents/THSX/tabbar.txt -> normal / transparent / hidden(默认，全隐藏但可点)
+ (void)applyTabBarAppearance;

/// 在 vcs 里找标题包含 text 的下标（找不到返回 -1）
+ (NSInteger)indexOfTabContaining:(NSString *)text in:(NSArray *)vcs;

@end
