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

@end
