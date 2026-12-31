//
//  THSXStockBar.h
//  股票/指数详情页底栏：去掉「社区」「买期货」，剩下按钮均分
//

#import <UIKit/UIKit.h>

@interface THSXStockBar : NSObject

/// 兼容入口（现已改为纯事件驱动，不再启动常驻定时器）
+ (void)startWatching;

/// 在 App 自己布局之后调用（hook VC 的布局方法），保证我们的均分是最后一次写入
+ (void)applyLayout;

/// 仅在指定容器视图内处理底栏（避免扫描整个 keyWindow）
+ (void)applyLayoutInView:(UIView *)root;

/// 过滤 HXStockDetailBottomToolbarsView 的 configItems 数据源（直接剔除「社区」「买期货」）
+ (NSArray *)filterConfigItems:(NSArray *)items;

/// 直接对 HXStockDetailBottomToolbarsView 实例执行均分与兜底隐藏
+ (void)layoutToolbarView:(UIView *)toolbarView;

@end
