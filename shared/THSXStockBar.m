//
//  THSXStockBar.m
//  股票详情页底栏：隐藏「社区」，其余按钮均分底栏宽度
//  关键点：App 每次布局都会重排这些格子，所以必须在它布局完之后再写一次（见 applyLayout）
//

#import "THSXStockBar.h"
#import "THSXCore.h"
#import <objc/runtime.h>
#import <math.h>

static dispatch_source_t gBarTimer = nil;
static dispatch_source_t gFastTimer = nil;
static IMP gOrigRowLayout = NULL;
static __weak UIView *gRow = nil;          // [70,0 360x44]
static __weak UIView *gCommunityCell = nil; // [90,0 90x44]

@interface THSXStockBar ()
+ (void)relayoutRow:(UIView *)row communityCell:(UIView *)cell;
+ (void)attachLayoutHookToRow:(UIView *)row;
@end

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

#pragma mark - 均分

+ (void)relayoutRow:(UIView *)row communityCell:(UIView *)cell {
    if (!row || !cell) return;

    if (!cell.hidden) {
        cell.hidden = YES;
        THSXLog(@"STOCK 详情页底栏：已隐藏「社区」");
    }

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

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < visible.count; i++) {
        UIView *c = visible[i];
        CGRect want = CGRectMake(cellW * (CGFloat)i, 0, cellW, 44);
        if (!CGRectEqualToRect(c.frame, want)) c.frame = want;

        // 格子内部的按钮/图标跟着居中
        for (UIView *sub in c.subviews) {
            CGFloat w = sub.bounds.size.width;
            if (w <= 0 || w > cellW) continue;
            CGRect f = sub.frame;
            if (fabs(f.origin.x - (cellW - w) / 2.0) > 0.5) {
                f.origin.x = (cellW - w) / 2.0;
                sub.frame = f;
            }
        }
    }
    [CATransaction commit];
}

#pragma mark - 让“重排”成为这一行最后一次布局

static void THSXRowLayoutHook(id self, SEL _cmd);

+ (void)attachLayoutHookToRow:(UIView *)row {
    if (!row) return;
    static const void *kHookedKey = &kHookedKey;
    if (objc_getAssociatedObject(row, kHookedKey)) return;
    if (![THSXNameOf(row) isEqualToString:@"UIView"]) return;   // 只处理普通 UIView 容器

    static Class rowSubclass = Nil;
    if (!rowSubclass) {
        Method m = class_getInstanceMethod([UIView class], @selector(layoutSubviews));
        gOrigRowLayout = method_getImplementation(m);
        rowSubclass = objc_allocateClassPair([UIView class], "THSXStockBarRow", 0);
        class_addMethod(rowSubclass, @selector(layoutSubviews), (IMP)THSXRowLayoutHook,
                        method_getTypeEncoding(m));
        objc_registerClassPair(rowSubclass);
    }
    object_setClass(row, rowSubclass);
    objc_setAssociatedObject(row, kHookedKey, @(YES), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    THSXLog(@"STOCK 底栏行已挂布局钩子（%@）", THSXNameOf(row));
}

static void THSXRowLayoutHook(id self, SEL _cmd) {
    if (gOrigRowLayout) ((void (*)(id, SEL))gOrigRowLayout)(self, _cmd);
    UIView *row = gRow;
    UIView *cell = gCommunityCell;
    if (row && cell && self == (id)row) {
        [THSXStockBar relayoutRow:row communityCell:cell];
    }
}

#pragma mark - 入口

/// 上次找到的底栏行现在是否仍是最上层可见的那一条。
/// 用 hitTest 而不是只判 window：详情页 A 被 B 压住时 A 的视图还在 window 里，
/// 仅判 window 会导致 B 的底栏永远不被处理。
static BOOL THSXBarIsOnTop(UIWindow *key) {
    UIView *row = gRow;
    if (!row || !gCommunityCell || row.window != key) return NO;
    CGPoint c = [row convertPoint:CGPointMake(CGRectGetMidX(row.bounds),
                                             CGRectGetMidY(row.bounds))
                          toView:key];
    UIView *hit = [key hitTest:c withEvent:nil];
    return hit && [hit isDescendantOfView:row];
}

+ (void)applyLayout {
    UIWindow *key = THSXKeyWindow();
    if (THSXBarIsOnTop(key)) {
        [self relayoutRow:gRow communityCell:gCommunityCell];
        return;
    }
    [self ensureBar];
}

+ (void)ensureBar {
    UIWindow *key = THSXKeyWindow();
    if (!key) return;

    // 上一轮找到的底栏行还活着（且仍是最上层）就别再全树找「社区」按钮 ——
    // 原来 1s 一次的全窗口遍历完全没必要；页面切换由 viewDidAppear / viewDidLayoutSubviews 的 hook 触发。
    if (THSXBarIsOnTop(key)) {
        [self relayoutRow:gRow communityCell:gCommunityCell];
        return;
    }

    UIButton *community = THSXFindButtonWithTitle(key, @"社区", 0);
    if (!community) return;

    UIView *cell = community.superview;
    UIView *row = cell.superview;
    if (!cell || !row) return;

    gRow = row;
    gCommunityCell = cell;
    [self attachLayoutHookToRow:row];
    [self relayoutRow:row communityCell:cell];
}

+ (void)startWatching {
    if (THSXDisabled()) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gBarTimer) return;

            // 慢速：负责找到底栏
            gBarTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(gBarTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                                      (uint64_t)(1.0 * NSEC_PER_SEC),
                                      (uint64_t)(0.2 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gBarTimer, ^{
                [self ensureBar];
            });
            dispatch_resume(gBarTimer);

            // 快速：底栏出现后高频纠正（App 一重排就抢回来）
            gFastTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_t fast = gFastTimer;
            dispatch_source_set_timer(fast,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                                      (uint64_t)(0.12 * NSEC_PER_SEC),
                                      (uint64_t)(0.02 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(fast, ^{
                UIView *row = gRow;
                UIView *cell = gCommunityCell;
                if (row && cell && row.window) {
                    [self relayoutRow:row communityCell:cell];
                }
            });
            dispatch_resume(fast);

            [self ensureBar];
        });
    });
}

@end
