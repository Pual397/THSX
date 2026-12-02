//
//  THSXStockBar.h
//  股票详情页底栏：去掉「社区」，加入「笔记」「条件单」
//

#import <UIKit/UIKit.h>

@interface THSXStockBar : NSObject

/// 低频看护：定位详情页底栏并改造（可重复调用）
+ (void)startWatching;

/// 由 hook 传入：HXStockDetailBottomMenuOperationPanelHandler 实例
+ (void)setHandler:(id)handler;

/// 由 hook 传入：HXFenshiKlineNewOperationPanel 实例（读它的功能条目）
+ (void)cachePanel:(id)panel;

@end
