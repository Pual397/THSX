//
//  THSXStockBar.h
//  股票/指数详情页底栏：去掉「社区」「买期货」，剩下按钮均分
//

#import <UIKit/UIKit.h>

@interface THSXStockBar : NSObject

/// 低频看护：定位详情页底栏，隐藏「社区」并让剩余按钮均分
+ (void)startWatching;

/// 在 App 自己布局之后调用（hook VC 的布局方法），保证我们的均分是最后一次写入
+ (void)applyLayout;

@end
