//
//  THSXStockBar.m
//  股票详情页底栏：只隐藏「社区」，其余三个按钮均分底栏宽度
//

#import "THSXStockBar.h"
#import "THSXCore.h"
#import <objc/runtime.h>

static dispatch_source_t gBarTimer = nil;

@implementation THSXStockBar

#pragma mark - 查找

static UIButton *THSXFindButtonWithTitle(UIView *root, NSString *title, NSInteger depth) {
    if (!root || depth > 26) return nil;
    if ([root isKindOfClass:[UIButton class]]) {
        NSString *t = ((UIButton *)root).titleLabel.text;
        if (t.length && [t isEqualToString:title]) return (UIButton *)root;
    }
    for (UIView *sub in root.subviews) {
        UIButton *r = THSXFindButtonWithTitle(sub, title, depth + 1);
        if (r) return r;
    }
    return nil;
}

#pragma mark - 改造

+ (void)startWatching {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gBarTimer) return;
            gBarTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(gBarTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                                      (uint64_t)(1.0 * NSEC_PER_SEC),
                                      (uint64_t)(0.2 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gBarTimer, ^{
                [self ensureBar];
            });
            dispatch_resume(gBarTimer);
            [self ensureBar];
        });
    });
}

+ (void)ensureBar {
    UIWindow *key = THSXKeyWindow();
    if (!key) return;

    UIButton *community = THSXFindButtonWithTitle(key, @"社区", 0);
    if (!community) return;

    UIView *cell = community.superview;      // [90,0 90x44]
    UIView *row = cell.superview;            // [70,0 360x44]
    if (!cell || !row) return;

    if (!cell.hidden) {
        cell.hidden = YES;
        THSXLog(@"STOCK 详情页底栏：已隐藏「社区」");
    }

    // 收集仍然可见的格子（下单 / 删自选 / 功能）
    NSMutableArray<UIView *> *visible = [NSMutableArray array];
    for (UIView *sub in row.subviews) {
        if (sub.hidden) continue;
        if (sub.bounds.size.height < 40 || sub.bounds.size.height > 48) continue;
        if (sub.bounds.size.width < 40) continue;
        [visible addObject:sub];
    }
    if (visible.count < 2) return;

    CGFloat rowW = row.bounds.size.width > 10 ? row.bounds.size.width : 360;
    CGFloat cellW = rowW / (CGFloat)visible.count;

    for (NSUInteger i = 0; i < visible.count; i++) {
        UIView *c = visible[i];
        CGRect want = CGRectMake(cellW * (CGFloat)i, 0, cellW, 44);
        if (!CGRectEqualToRect(c.frame, want)) {
            c.frame = want;
            // 格子内部的按钮/图标跟着居中
            for (UIView *sub in c.subviews) {
                CGFloat w = sub.bounds.size.width;
                if (w <= 0 || w > cellW) continue;
                CGRect f = sub.frame;
                f.origin.x = (cellW - w) / 2.0;
                sub.frame = f;
            }
        }
    }
}

@end
