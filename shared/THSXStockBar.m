//
//  THSXStockBar.m
//  股票/指数详情页底栏：
//    1) 老结构（UIButton 格子）：隐藏「社区」，其余按钮均分底栏宽度
//    2) 新结构（HXStockDetailBottomToolbarsView 集合视图）：隐藏「社区」「买期货」，
//       其余格子均分（板块指数等详情页用这套）
//  关键点：App 每次布局都会重排这些格子，所以必须在它布局完之后再写一次（见 applyLayout）
//

#import "THSXStockBar.h"
#import "THSXCore.h"
#import <objc/runtime.h>
#import <math.h>

static IMP gOrigRowLayout = NULL;
static __weak UIView *gRow = nil;          // [70,0 360x44]
static __weak UIView *gCommunityCell = nil; // [90,0 90x44]
static __weak UICollectionView *gToolbarCV = nil; // HXStockDetailBottomToolbarsView 里的集合视图

@interface THSXStockBar ()
+ (void)relayoutRow:(UIView *)row communityCell:(UIView *)cell;
+ (void)attachLayoutHookToRow:(UIView *)row;
+ (void)ensureToolbar:(UIWindow *)key;
+ (void)layoutToolbar:(UICollectionView *)cv;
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
    if (![NSStringFromClass([row class]) isEqualToString:@"UIView"]) return;   // 只处理普通 UIView 容器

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

#pragma mark - 新结构：HXStockDetailBottomToolbarsView（集合视图）

/// 需要从详情页底栏移除的按钮标题
static BOOL THSXBarTitleIsTarget(NSString *t) {
    return [t isEqualToString:@"社区"] || [t isEqualToString:@"买期货"];
}

static BOOL THSXViewHasTargetTitle(UIView *view, NSInteger depth) {
    if (!view || depth > 6) return NO;
    if ([view isKindOfClass:[UILabel class]]) {
        if (THSXBarTitleIsTarget(((UILabel *)view).text)) return YES;
    } else if ([view isKindOfClass:[UIButton class]]) {
        if (THSXBarTitleIsTarget([(UIButton *)view currentTitle])) return YES;
    }
    for (UIView *sub in view.subviews) {
        if (THSXViewHasTargetTitle(sub, depth + 1)) return YES;
    }
    return NO;
}

static const void *kTHSXHiddenToolbarCellKey = &kTHSXHiddenToolbarCellKey;

static void THSXCollectToolbarCells(UIView *v, NSInteger depth,
                                    NSMutableArray<UICollectionViewCell *> *out,
                                    NSMutableSet *seen) {
    if (!v || depth > 2) return;
    if ([v isKindOfClass:[UICollectionViewCell class]]) {
        if (![seen containsObject:v]) {
            [seen addObject:v];
            [out addObject:(UICollectionViewCell *)v];
        }
        return;
    }
    for (UIView *sub in v.subviews) {
        THSXCollectToolbarCells(sub, depth + 1, out, seen);
    }
}

/// 单元格变宽/变窄后，把内部图标和标题重新摆到水平居中位置
static void THSXReflowToolbarCell(UICollectionViewCell *cell, CGFloat oldW, CGFloat newW) {
    UIView *content = cell.contentView;
    if (!content || oldW <= 1.0) return;
    CGFloat delta = (newW - oldW) / 2.0;
    for (UIView *sub in content.subviews) {
        if (sub.hidden) continue;
        CGRect f = sub.frame;
        if (f.origin.x <= 1.0 && f.size.width >= oldW - 1.0) {
            // 标题这类通栏视图：跟着新宽度拉满
            f.origin.x = 0;
            f.size.width = newW;
            sub.frame = f;
        } else if (fabs(CGRectGetMidX(f) - oldW / 2.0) <= 2.0) {
            // 原本就居中的（图标）：新宽度下继续居中
            f.origin.x = (newW - f.size.width) / 2.0;
            sub.frame = f;
        } else if (fabs(delta) > 0.01) {
            // 跟着居中元素一起平移的小角标
            f.origin.x += delta;
            sub.frame = f;
        }
    }
}

static void THSXCollectToolbars(UIView *v, NSInteger depth, NSMutableArray<UICollectionView *> *out) {
    if (!v || depth > 24) return;
    if ([v isKindOfClass:[UICollectionView class]]) {
        UICollectionView *cv = (UICollectionView *)v;
        id ds = cv.dataSource;
        NSString *dsName = ds ? THSXNameOf(ds) : @"";
        if ([dsName containsString:@"BottomToolbar"] || [dsName containsString:@"StockDetailBottom"]) {
            [out addObject:cv];
        }
    }
    for (UIView *sub in v.subviews) {
        THSXCollectToolbars(sub, depth + 1, out);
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
    if (!key) return;
    if (THSXBarIsOnTop(key)) {
        [self relayoutRow:gRow communityCell:gCommunityCell];
        [self ensureToolbar:key];
        return;
    }
    [self ensureBar];
}

+ (void)ensureBar {
    UIWindow *key = THSXKeyWindow();
    if (!key) return;

    // 上一轮找到的底栏行还活着（且仍是最上层）就别再全树找「社区」按钮 ——
    // 页面切换由 viewDidAppear / viewDidLayoutSubviews 的 hook 触发。
    if (THSXBarIsOnTop(key)) {
        [self relayoutRow:gRow communityCell:gCommunityCell];
    } else {
        UIButton *community = THSXFindButtonWithTitle(key, @"社区", 0);
        if (community) {
            UIView *cell = community.superview;
            UIView *row = cell.superview;
            if (cell && row) {
                gRow = row;
                gCommunityCell = cell;
                [self attachLayoutHookToRow:row];
                [self relayoutRow:row communityCell:cell];
            }
        }
    }

    [self ensureToolbar:key];
}

/// 找新结构底栏（HXStockDetailBottomToolbarsView 里的集合视图）。可能有多个详情页/多页缓存，
/// 只处理中心点确实落在屏幕内的那条，避免改到横向翻页里离屏页面上的底栏。
+ (void)ensureToolbar:(UIWindow *)key {
    NSMutableArray<UICollectionView *> *cvs = [NSMutableArray array];
    THSXCollectToolbars(key, 0, cvs);
    UICollectionView *best = nil;
    for (UICollectionView *cv in cvs) {
        CGPoint c = [cv convertPoint:CGPointMake(CGRectGetMidX(cv.bounds),
                                                 CGRectGetMidY(cv.bounds))
                              toView:key];
        if (!CGRectContainsPoint(key.bounds, c)) continue;
        [self layoutToolbar:cv];
        if (!best) best = cv;
    }
    gToolbarCV = best;
}

static const void *kTHSXToolbarTouchedKey = &kTHSXToolbarTouchedKey;

+ (void)layoutToolbar:(UICollectionView *)cv {
    if (!cv || !cv.window) return;

    NSMutableArray<UICollectionViewCell *> *cells = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (UICollectionViewCell *c in cv.visibleCells) {
        if (![seen containsObject:c]) {
            [seen addObject:c];
            [cells addObject:c];
        }
    }
    THSXCollectToolbarCells(cv, 0, cells, seen);
    if (cells.count == 0) return;

    NSMutableArray<UICollectionViewCell *> *shown = [NSMutableArray array];
    NSInteger hiddenTargets = 0;
    for (UICollectionViewCell *cell in cells) {
        if (THSXViewHasTargetTitle(cell, 0)) {
            hiddenTargets++;
            objc_setAssociatedObject(cell, kTHSXHiddenToolbarCellKey, @(YES), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            if (!cell.hidden) {
                cell.hidden = YES;
                THSXLog(@"STOCK 详情页底栏：已隐藏「社区/买期货」");
            }
        } else {
            if (objc_getAssociatedObject(cell, kTHSXHiddenToolbarCellKey)) {
                // 格子被 App 复用成了别的按钮：恢复显示，避免这个按钮凭空消失
                objc_setAssociatedObject(cell, kTHSXHiddenToolbarCellKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                cell.hidden = NO;
            }
            [shown addObject:cell];
        }
    }

    BOOL wasTouched = [objc_getAssociatedObject(cv, kTHSXToolbarTouchedKey) boolValue];
    if (hiddenTargets == 0 && !wasTouched) return;   // 不含目标按钮的底栏原样不动
    if (shown.count == 0) return;
    objc_setAssociatedObject(cv, kTHSXToolbarTouchedKey, @(YES), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    [shown sortUsingComparator:^NSComparisonResult(id a, id b) {
        CGFloat ax = ((UIView *)a).frame.origin.x, bx = ((UIView *)b).frame.origin.x;
        if (ax < bx) return NSOrderedAscending;
        if (ax > bx) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    CGFloat totalW = cv.bounds.size.width;
    if (totalW < 20) return;
    CGFloat cellH = cv.bounds.size.height > 10 ? cv.bounds.size.height : 44;
    CGFloat cellW = totalW / (CGFloat)shown.count;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < shown.count; i++) {
        UICollectionViewCell *cell = shown[i];
        CGRect want = CGRectMake(cellW * (CGFloat)i, 0, cellW, cellH);
        CGFloat oldW = cell.frame.size.width;
        if (!CGRectEqualToRect(cell.frame, want)) cell.frame = want;
        if (fabs(oldW - cellW) > 0.5) THSXReflowToolbarCell(cell, oldW, cellW);
    }
    [CATransaction commit];
}

+ (NSArray *)filterConfigItems:(NSArray *)items {
    if (THSXDisabled() || ![items isKindOfClass:[NSArray class]] || items.count == 0) return items;
    static NSArray<NSString *> *keys = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = @[@"title", @"text", @"name", @"itemTitle", @"buttonTitle", @"displayTitle"];
    });
    NSMutableArray *kept = [NSMutableArray arrayWithCapacity:items.count];
    BOOL removed = NO;
    for (id item in items) {
        BOOL drop = NO;
        for (NSString *k in keys) {
            SEL sel = NSSelectorFromString(k);
            if (![item respondsToSelector:sel]) continue;
            @try {
                id v = [item valueForKey:k];
                if ([v isKindOfClass:[NSString class]] && THSXBarTitleIsTarget((NSString *)v)) {
                    drop = YES;
                    break;
                }
            } @catch (NSException *e) {}
        }
        if (drop) {
            removed = YES;
        } else {
            [kept addObject:item];
        }
    }
    if (!removed || kept.count == 0) return items;
    THSXLog(@"STOCK 数据源已过滤「社区/买期货」(%lu -> %lu)",
            (unsigned long)items.count, (unsigned long)kept.count);
    return [kept copy];
}

+ (void)layoutToolbarView:(UIView *)toolbarView {
    if (THSXDisabled() || !toolbarView || !toolbarView.window) return;
    UICollectionView *cv = nil;
    if ([toolbarView respondsToSelector:NSSelectorFromString(@"tapsCollectionView")]) {
        @try {
            id v = [toolbarView valueForKey:@"tapsCollectionView"];
            if ([v isKindOfClass:[UICollectionView class]]) cv = (UICollectionView *)v;
        } @catch (NSException *e) {}
    }
    if (!cv) {
        NSMutableArray<UICollectionView *> *cvs = [NSMutableArray array];
        THSXCollectToolbars(toolbarView, 0, cvs);
        cv = cvs.firstObject;
    }
    if (cv) {
        gToolbarCV = cv;
        [self layoutToolbar:cv];
    }
}

+ (void)applyLayoutInView:(UIView *)root {
    if (THSXDisabled() || !root) return;
    UIWindow *key = root.window ?: THSXKeyWindow();
    if (!key) return;
    if (THSXBarIsOnTop(key)) {
        [self relayoutRow:gRow communityCell:gCommunityCell];
    } else {
        UIButton *community = THSXFindButtonWithTitle(root, @"社区", 0);
        if (community) {
            UIView *cell = community.superview;
            UIView *row = cell.superview;
            if (cell && row) {
                gRow = row;
                gCommunityCell = cell;
                [self attachLayoutHookToRow:row];
                [self relayoutRow:row communityCell:cell];
            }
        }
    }
    NSMutableArray<UICollectionView *> *cvs = [NSMutableArray array];
    THSXCollectToolbars(root, 0, cvs);
    for (UICollectionView *cv in cvs) {
        [self layoutToolbar:cv];
        gToolbarCV = cv;
    }
}

+ (void)startWatching {
    // 1.18.0: 已改为纯事件驱动（由 HXStockDetailBottomToolbarsView / VC 布局 hook 触发），不再启动常驻定时器
}

@end
