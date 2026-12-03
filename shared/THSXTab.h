//
//  THSXTab.h
//  底栏裁剪 + 启动默认页
//

#import <UIKit/UIKit.h>

@interface THSXTab : NSObject

/// 白名单：默认「行情 / 自选 / 交易」；可用 Documents/THSX/keep-tabs.txt 覆盖（每行一个标题）
+ (NSArray<NSString *> *)keepTitles;

/// 只隐藏底栏里不在白名单的「格子视图」，viewControllers 保持原样（避免下标错位）
+ (void)applyTabBarItemVisibility;

/// 底栏外观：Documents/THSX/tabbar.txt -> normal / transparent(默认) / hidden
+ (void)applyTabBarAppearance;

/// 在 vcs 里找标题包含 text 的下标（找不到返回 -1）
+ (NSInteger)indexOfTabContaining:(NSString *)text in:(NSArray<UIViewController *> *)vcs;

/// 启动后把默认页切到「自选」
+ (void)startDefaultTabWatching;

/// 诊断包/功能包统一入口（等价于 startDefaultTabWatching）
+ (void)startWatching;

@end
