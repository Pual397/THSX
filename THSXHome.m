//
//  THSXHome.m
//  首页改造（v0.7.0 重写）：
//  不再搬动 App 的任何 view（0.6.0 会跟 App 的布局互相打架，宫格被压成 0 宽 → 整页空白）。
//  现在的做法：宫格原地不动，隐藏它的兄弟视图 + 导航条，用 contentInset 把它推到底部。
//

#import "THSXHome.h"
#import "THSXDiag.h"
#import <objc/message.h>
#import <math.h>

#define THSX_ROWS_MIN 2
#define THSX_ROWS_MAX 5

@interface THSXHome ()
+ (UIViewController *)findHomeViewControllerFrom:(UIViewController *)vc depth:(NSInteger)depth;
+ (void)applyToPage:(UIViewController *)page grid:(UICollectionView *)grid;
+ (CGFloat)rowHeightForGrid:(UICollectionView *)grid lineSpacing:(CGFloat *)outSpacing;
+ (void)tick;
@end

@implementation THSXHome

#pragma mark - 设置

+ (BOOL)enabled {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:@"THSX.home.clean"] == nil) return YES;
    return [d boolForKey:@"THSX.home.clean"];
}

+ (void)setEnabled:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:@"THSX.home.clean"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

+ (NSInteger)rows {
    NSInteger r = [[NSUserDefaults standardUserDefaults] integerForKey:@"THSX.home.rows"];
    if (r <= 0) r = 3;
    if (r < THSX_ROWS_MIN) r = THSX_ROWS_MIN;
    if (r > THSX_ROWS_MAX) r = THSX_ROWS_MAX;
    return r;
}

+ (void)setRows:(NSInteger)rows {
    if (rows < THSX_ROWS_MIN) rows = THSX_ROWS_MIN;
    if (rows > THSX_ROWS_MAX) rows = THSX_ROWS_MAX;
    [[NSUserDefaults standardUserDefaults] setInteger:rows forKey:@"THSX.home.rows"];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

+ (NSInteger)desiredMaxCells {
    return MAX(10, 5 * [self rows]);
}

#pragma mark - 查找

static UIViewController *THSXViewControllerFor(UIView *view) {
    UIResponder *r = view;
    while (r) {
        if ([r isKindOfClass:[UIViewController class]]) return (UIViewController *)r;
        r = [r nextResponder];
    }
    return nil;
}

static UICollectionView *THSXFindGrid(UIView *root, NSInteger depth) {
    if (!root || depth > 40) return nil;
    if ([root isKindOfClass:[UICollectionView class]]) {
        UICollectionView *cv = (UICollectionView *)root;
        for (UICollectionViewCell *cell in cv.visibleCells) {
            if ([THSXNameOf(cell) containsString:@"HXHomePageGridCell"]) return cv;
        }
        for (UIView *sub in cv.subviews) {
            if ([THSXNameOf(sub) containsString:@"HXHomePageGridCell"]) return cv;
        }
    }
    for (UIView *sub in root.subviews) {
        UICollectionView *r = THSXFindGrid(sub, depth + 1);
        if (r) return r;
    }
    return nil;
}

static NSInteger THSXGridItemCount(UICollectionView *grid) {
    id ds = grid.dataSource;
    SEL sel = @selector(collectionView:numberOfItemsInSection:);
    if (ds && [ds respondsToSelector:sel]) {
        NSInteger (*fn)(id, SEL, UICollectionView *, NSInteger) =
            (NSInteger (*)(id, SEL, UICollectionView *, NSInteger))objc_msgSend;
        return fn(ds, sel, grid, 0);
    }
    return -1;
}

static UIScrollView *THSXScrollFor(UIView *view) {
    UIView *p = view.superview;
    while (p) {
        if ([p isKindOfClass:[UIScrollView class]]) return (UIScrollView *)p;
        p = p.superview;
    }
    return nil;
}

#pragma mark - 布局

+ (CGFloat)rowHeightForGrid:(UICollectionView *)grid lineSpacing:(CGFloat *)outSpacing {
    CGFloat h = 70.0;
    CGFloat spacing = 0.0;
    UICollectionViewLayout *layout = grid.collectionViewLayout;
    if ([layout isKindOfClass:[UICollectionViewFlowLayout class]]) {
        UICollectionViewFlowLayout *flow = (UICollectionViewFlowLayout *)layout;
        if (flow.itemSize.height > 1) h = flow.itemSize.height;
        else if (flow.estimatedItemSize.height > 1) h = flow.estimatedItemSize.height;
        spacing = MAX(0.0, flow.minimumLineSpacing);
    }
    if (outSpacing) *outSpacing = spacing;
    return h;
}

/// 只隐藏，不动层级：pageView 里保留 keep 的祖先链，其余全隐藏
static BOOL THSXHideExceptChain(UIView *parent, UIView *keep) {
    BOOL changed = NO;
    for (UIView *sub in parent.subviews) {
        if (sub == keep || [keep isDescendantOfView:sub]) continue;
        if (!sub.hidden) { sub.hidden = YES; changed = YES; }
    }
    return changed;
}

/// 宫格的所有兄弟（含 UIStackView 的 arrangedSubviews）隐藏
static BOOL THSXHideGridSiblings(UIView *gridView) {
    UIView *parent = gridView.superview;
    if (!parent) return NO;
    BOOL changed = NO;
    if ([parent isKindOfClass:[UIStackView class]]) {
        for (UIView *v in ((UIStackView *)parent).arrangedSubviews) {
            if (v == gridView) continue;
            if (!v.hidden) { v.hidden = YES; changed = YES; }
        }
    }
    for (UIView *v in parent.subviews) {
        if (v == gridView) continue;
        if (!v.hidden) { v.hidden = YES; changed = YES; }
    }
    return changed;
}

/// 浮动栏（关注/推荐/热榜/咨询）等子控制器：直接隐藏它们的 view
static BOOL THSXHidePopupChildren(UIViewController *page) {
    BOOL changed = NO;
    for (UIViewController *child in page.childViewControllers) {
        NSString *n = THSXNameOf(child).lowercaseString;
        if ([n containsString:@"discoverpopup"] || [n containsString:@"valueaddedservice"]) {
            if (child.isViewLoaded && !child.view.hidden) {
                child.view.hidden = YES;
                changed = YES;
            }
        }
    }
    return changed;
}

+ (void)applyToPage:(UIViewController *)page grid:(UICollectionView *)grid {
    UIView *pageView = page.view;
    UIView *gridView = grid.superview;
    if (!pageView || !gridView) return;

    UIScrollView *scroll = THSXScrollFor(gridView);
    if (!scroll) {
        THSXLog(@"HOME 宫格不在 UIScrollView 里，跳过");
        return;
    }

    BOOL changed = NO;

    // 1) 隐藏导航条等（保留 scroll 的祖先链）
    changed |= THSXHideExceptChain(pageView, scroll);
    // 2) 隐藏宫格的兄弟（决策工具行 / 推荐流 / 浮动面板都在这条链里）
    changed |= THSXHideGridSiblings(gridView);
    // 3) 隐藏浮动面板子控制器
    changed |= THSXHidePopupChildren(page);

    // 4) 行数：只改高度约束（找不到就改 frame），让宫格容器变高
    //    数据不够时按实际条数收敛，避免底部留一条空白
    NSInteger rows = [self rows];
    NSInteger items = THSXGridItemCount(grid);
    if (items > 0) {
        NSInteger fitRows = (items + 4) / 5;
        if (fitRows < THSX_ROWS_MIN) fitRows = THSX_ROWS_MIN;
        if (fitRows < rows) rows = fitRows;
    }
    CGFloat spacing = 0;
    CGFloat rowH = [self rowHeightForGrid:grid lineSpacing:&spacing];
    CGFloat targetH = rows * rowH + (rows - 1) * spacing;

    BOOL resized = NO;
    if (fabs(gridView.frame.size.height - targetH) > 0.5) {
        NSMutableArray<NSLayoutConstraint *> *cands = [NSMutableArray array];
        [cands addObjectsFromArray:gridView.constraints];
        if (gridView.superview) [cands addObjectsFromArray:gridView.superview.constraints];
        for (NSLayoutConstraint *c in cands) {
            if (c.firstAttribute != NSLayoutAttributeHeight) continue;
            if (c.firstItem != gridView && c.secondItem != gridView) continue;
            if (fabs(c.constant - targetH) > 0.5) {
                c.constant = targetH;
                resized = YES;
            }
        }
        if (!resized) {
            CGRect f = gridView.frame;
            f.size.height = targetH;
            gridView.frame = f;
            resized = YES;
        }
        changed = YES;
    }

    if (changed) {
        [scroll setNeedsLayout];
        [scroll layoutIfNeeded];
    }

    // 5) 内容置底：用 contentInset 把宫格推到视口底部（不改 App 的布局）
    CGRect gridInScroll = [gridView convertRect:gridView.bounds toView:scroll];
    CGFloat contentY = gridInScroll.origin.y + scroll.contentOffset.y;
    CGFloat inset = scroll.bounds.size.height - gridInScroll.size.height - contentY;
    if (inset < 0) inset = 0;

    if (fabs(scroll.contentInset.top - inset) > 0.5) {
        UIEdgeInsets insets = scroll.contentInset;
        insets.top = inset;
        scroll.contentInset = insets;
        changed = YES;
    }
    if (fabs(scroll.contentOffset.y) > 0.5) {
        [scroll setContentOffset:CGPointZero animated:NO];
        changed = YES;
    }
    if (scroll.scrollEnabled) {
        scroll.scrollEnabled = NO;
        changed = YES;
    }
    if (scroll.showsVerticalScrollIndicator) {
        scroll.showsVerticalScrollIndicator = NO;
        changed = YES;
    }

    if (changed) {
        THSXLog(@"HOME 应用：rows=%ld rowH=%.0f items=%ld inset=%.0f 约束=%d grid=%@",
                (long)rows, rowH, (long)THSXGridItemCount(grid), inset, (int)resized,
                THSXNameOf(grid));
    }
}

#pragma mark - 入口

+ (void)handleAppear:(UIViewController *)vc {
    if (!vc || !vc.isViewLoaded) return;
    if (![THSXNameOf(vc).lowercaseString containsString:@"homepage"]) return;
    if (![self enabled]) return;
    UICollectionView *grid = THSXFindGrid(vc.view, 0);
    if (!grid) return;
    [self applyToPage:vc grid:grid];
}

+ (void)applyNow {
    if (![self enabled]) {
        THSXLog(@"HOME 精简已关闭");
        return;
    }
    UIWindow *key = [THSXDiag keyWindow];
    UIViewController *page = [self findHomeViewControllerFrom:key.rootViewController depth:0];
    if (!page) {
        THSXLog(@"HOME 没找到首页 VC");
        return;
    }
    UICollectionView *grid = THSXFindGrid(page.view, 0);
    if (!grid) {
        THSXLog(@"HOME 首页里没找到宫格");
        return;
    }
    [self applyToPage:page grid:grid];
}

+ (void)restorePage {
    UIWindow *key = [THSXDiag keyWindow];
    UIViewController *page = [self findHomeViewControllerFrom:key.rootViewController depth:0];
    if (!page) return;
    UIView *pageView = page.view;
    for (UIView *sub in pageView.subviews) sub.hidden = NO;

    UICollectionView *grid = THSXFindGrid(pageView, 0);
    UIView *gridView = grid.superview;
    UIScrollView *scroll = THSXScrollFor(gridView);
    if (scroll) {
        UIEdgeInsets insets = scroll.contentInset;
        insets.top = 0;
        scroll.contentInset = insets;
        scroll.scrollEnabled = YES;
        scroll.showsVerticalScrollIndicator = YES;
    }
    if (gridView.superview) {
        for (UIView *v in gridView.superview.subviews) v.hidden = NO;
    }
    for (UIViewController *child in page.childViewControllers) {
        if (child.isViewLoaded) child.view.hidden = NO;
    }
    THSXLog(@"HOME 已还原首页");
}

+ (UIViewController *)findHomeViewControllerFrom:(UIViewController *)vc depth:(NSInteger)depth {
    if (!vc || depth > 10) return nil;
    if ([THSXNameOf(vc).lowercaseString containsString:@"homepage"]) {
        if (vc.isViewLoaded) return vc;
    }
    UIViewController *r = [self findHomeViewControllerFrom:vc.presentedViewController depth:depth + 1];
    if (r) return r;
    for (UIViewController *child in vc.childViewControllers) {
        r = [self findHomeViewControllerFrom:child depth:depth + 1];
        if (r) return r;
    }
    return nil;
}

#pragma mark - 看护

static dispatch_source_t gWatchTimer = nil;

+ (void)startWatching {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gWatchTimer) return;
            gWatchTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(gWatchTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                                      (uint64_t)(1.5 * NSEC_PER_SEC),
                                      (uint64_t)(0.3 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gWatchTimer, ^{
                [self tick];
            });
            dispatch_resume(gWatchTimer);
        });
    });
}

+ (void)tick {
    if (![self enabled]) return;
    UIWindow *key = [THSXDiag keyWindow];
    if (!key) return;
    UIViewController *page = [self findHomeViewControllerFrom:key.rootViewController depth:0];
    if (!page) return;
    UICollectionView *grid = THSXFindGrid(page.view, 0);
    if (!grid) return;
    [self applyToPage:page grid:grid];
}

#pragma mark - 诊断

+ (NSString *)diagnoseText {
    NSMutableString *sb = [NSMutableString string];
    [sb appendFormat:@"=== 首页宫格诊断 ===\n"];
    [sb appendFormat:@"精简开关=%d 行数=%ld 期望格子数=%ld\n",
     [self enabled], (long)[self rows], (long)[self desiredMaxCells]];

    UIWindow *key = [THSXDiag keyWindow];
    UIViewController *page = [self findHomeViewControllerFrom:key.rootViewController depth:0];
    [sb appendFormat:@"首页 VC=%@\n", THSXNameOf(page)];

    UICollectionView *grid = page ? THSXFindGrid(page.view, 0) : nil;
    if (!grid) {
        [sb appendString:@"没找到宫格（可能不在首页）\n"];
        return sb;
    }

    UIView *gridView = grid.superview;
    UIScrollView *scroll = THSXScrollFor(gridView);
    [sb appendFormat:@"宫格=%@ frame=[%.1f,%.1f %.1fx%.1f]\n",
     THSXNameOf(grid), grid.frame.origin.x, grid.frame.origin.y,
     grid.frame.size.width, grid.frame.size.height];
    [sb appendFormat:@"宫格容器=%@ frame=[%.1f,%.1f %.1fx%.1f]\n",
     THSXNameOf(gridView), gridView.frame.origin.x, gridView.frame.origin.y,
     gridView.frame.size.width, gridView.frame.size.height];
    [sb appendFormat:@"滚动视图=%@ inset=%.1f offset=%.1f enabled=%d\n",
     THSXNameOf(scroll), scroll.contentInset.top, scroll.contentOffset.y, (int)scroll.scrollEnabled];
    [sb appendFormat:@"item 数=%ld 可见 cell=%lu\n",
     (long)THSXGridItemCount(grid), (unsigned long)grid.visibleCells.count];
    [sb appendFormat:@"布局=%@\n", THSXNameOf(grid.collectionViewLayout)];
    if ([grid.collectionViewLayout isKindOfClass:[UICollectionViewFlowLayout class]]) {
        UICollectionViewFlowLayout *f = (UICollectionViewFlowLayout *)grid.collectionViewLayout;
        [sb appendFormat:@"  itemSize=%.1fx%.1f lineSpacing=%.1f\n",
         f.itemSize.width, f.itemSize.height, f.minimumLineSpacing];
    }

    Class cacheCls = NSClassFromString(@"HXFeedAppCloudCacheManager");
    if (cacheCls) {
        id mgr = [cacheCls performSelector:NSSelectorFromString(@"sharedInstance")];
        if (mgr) {
            long maxCount = 0;
            SEL selMax = NSSelectorFromString(@"maxGridCount");
            if ([mgr respondsToSelector:selMax]) {
                long (*fn)(id, SEL) = (long (*)(id, SEL))objc_msgSend;
                maxCount = fn(mgr, selMax);
            }
            id arr = [mgr valueForKey:@"myAppShowArr"];
            [sb appendFormat:@"缓存管理器 maxGridCount=%ld myAppShowArr=%ld\n",
             maxCount, (long)[arr count]];
        }
    }

    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (UICollectionViewCell *cell in grid.visibleCells) {
        for (UIView *sub in cell.contentView.subviews) {
            if ([sub isKindOfClass:[UILabel class]] && ((UILabel *)sub).text.length) {
                [titles addObject:((UILabel *)sub).text];
                break;
            }
        }
        if (titles.count >= 30) break;
    }
    [sb appendFormat:@"可见标题(%lu)=%@\n", (unsigned long)titles.count,
     [titles componentsJoinedByString:@", "]];
    return sb;
}

@end
