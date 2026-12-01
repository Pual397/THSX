//
//  THSXTab.h
//  底栏裁剪 + 启动默认页
//

#import <UIKit/UIKit.h>

@interface THSXTab : NSObject

/// 白名单：默认「行情 / 自选 / 交易」；可用 Documents/THSX/keep-tabs.txt 覆盖（每行一个标题）
+ (NSArray<NSString *> *)keepTitles;

+ (NSArray *)filterViewControllers:(NSArray *)vcs tag:(NSString *)tag;
+ (NSArray *)filterItems:(NSArray *)items tag:(NSString *)tag;

/// 启动后把默认页切到「自选」
+ (void)startDefaultTabWatching;

@end
