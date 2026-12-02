//
//  THSXStockBar.h
//  股票详情页底栏：去掉「社区」，剩下三个按钮均分
//

#import <UIKit/UIKit.h>

@interface THSXStockBar : NSObject

/// 低频看护：定位详情页底栏，隐藏「社区」并让剩余按钮均分
+ (void)startWatching;

@end
