//
//  THSXHome.m
//

#import "THSXHome.h"
#import "THSXDiag.h"
#import <objc/message.h>
#import <math.h>

#define THSX_TRAY_TAG 0x7B5D0002
#define THSX_ROWS_MIN 2
#define THSX_ROWS_MAX 5

@interface THSXHome ()
+ (UIViewController *)findHomeViewControllerFrom:(UIViewController *)vc depth:(NSInteger)depth;
+ (void)applyToPage:(UIViewController *)page grid:(UICollectionView *)grid;
+ (CGFloat)trayHeightForGrid:(UICollectionView *)grid;
+ (void)tick;
@end

// 宫格原来的家，用于"关闭精简"时还原
static __weak UIView *gOriginalSuperview = nil;
static CGRect gOriginalFrame = {{0, 0}, {0, 0}};
static NSUInteger gOriginalIndex = 0;

@implementation THSXHome

#pragma mark - 设置

+ (BOOL)enabled {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if ([d objectForKey:@"THSX.home.clean"] == nil) return YES;   // 默认开启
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
    NSInteger cols = 5;   // 首页宫格固定 5 列
    NSInteger n = cols * [self rows];
    return MAX(10, n);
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

/// 找工具宫格：cell 类名里带 HXHomePageGridCell 的 UICollectionView
static UICollectionView *THSXFindGrid(UIView *root, NSInteger depth) {
    if (!root || depth > 40) return nil;
    if ([root isKindOfClass:[UICollectionView class]]) {
        UICollectionView *cv = (UICollectionView *)root;
        for (UICollectionViewCell *cell in cv.visibleCells) {
            if ([THSXNameOf(cell) containsString:@"HXHomePageGridCell"]) return cv;
        }
        // 还没渲染出 cell：看它注册/复用的 cell 类名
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

+ (CGFloat)trayHeightForGrid:(UICollectionView *)grid {
    NSInteger rows = [self rows];
    CGFloat spacing = 0;
    CGFloat rowH = [self rowHeightForGrid:grid lineSpacing:&spacing];
    CGFloat height = rows * rowH + (rows - 1) * spacing;
    CGFloat maxH = [UIScreen mainScreen].bounds.size.height;
    if (height > maxH) height = maxH;
    return height;
}

+ (void)applyToPage:(UIViewController *)page grid:(UICollectionView *)grid {
    UIView *pageView = page.view;
    if (!pageView) return;

    UIView *gridView = grid.superview;
    if (!gridView || gridView == pageView) {
        THSXLog(@"HOME 宫格的父视图异常，跳过");
        return;
    }

    NSInteger rows = [self rows];
    CGFloat spacing = 0;
    CGFloat rowH = [self rowHeightForGrid:grid lineSpacing:&spacing];
    CGFloat height = [self trayHeightForGrid:grid];
    if (height > pageView.bounds.size.height) height = pageView.bounds.size.height;

    CGRect trayFrame = CGRectMake(0,
                                  pageView.bounds.size.height - height,
                                  pageView.bounds.size.width,
                                  height);

    UIView *tray = [pageView viewWithTag:THSX_TRAY_TAG];
    if (!tray) {
        tray = [[UIView alloc] initWithFrame:trayFrame];
        tray.tag = THSX_TRAY_TAG;
        tray.backgroundColor = [UIColor clearColor];
        tray.clipsToBounds = NO;
        tray.autoresizingMask = UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleWidth;
        [pageView addSubview:tray];
    } else {
        tray.frame = trayFrame;
        [pageView bringSubviewToFront:tray];
    }

    // 只留托盘，其余（导航条、整页滚动内容）全部隐藏
    for (UIView *sub in pageView.subviews) {
        if (sub == tray) continue;
        if (!sub.hidden) sub.hidden = YES;
    }

    // 把宫格搬进托盘
    if (gridView.superview != tray) {
        if (!gOriginalSuperview) {
            gOriginalSuperview = gridView.superview;
            gOriginalFrame = gridView.frame;
            gOriginalIndex = [gridView.superview.subviews indexOfObject:gridView];
        }
        [gridView removeFromSuperview];
        gridView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        gridView.frame = tray.bounds;
        [tray addSubview:gridView];
    } else {
        gridView.frame = tray.bounds;
    }
    gridView.hidden = NO;
    grid.scrollEnabled = NO;
    grid.backgroundColor = [UIColor clearColor];

    [gridView setNeedsLayout];
    [gridView layoutIfNeeded];
    [grid.collectionViewLayout invalidateLayout];
    [grid layoutIfNeeded];

    THSXLog(@"HOME 应用：rows=%ld rowH=%.0f spacing=%.0f items=%ld grid=%@ page=%@",
            (long)rows, rowH, spacing, (long)THSXGridItemCount(grid),
            THSXNameOf(grid), THSXNameOf(page));
}

#pragma mark - 入口

+ (void)handleAppear:(UIViewController *)vc {
    if (!vc || !vc.isViewLoaded) return;
    NSString *name = THSXNameOf(vc);
    if (![name.lowercaseString containsString:@"homepage"]) return;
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

    UIView *tray = [pageView viewWithTag:THSX_TRAY_TAG];
    if (tray) {
        UIView *gridView = tray.subviews.firstObject;
        if (gridView && gOriginalSuperview) {
            [gridView removeFromSuperview];
            NSUInteger idx = MIN(gOriginalIndex, gOriginalSuperview.subviews.count);
            [gOriginalSuperview insertSubview:gridView atIndex:idx];
            gridView.frame = gOriginalFrame;
        }
        [tray removeFromSuperview];
    }
    for (UIView *sub in pageView.subviews) {
        sub.hidden = NO;
    }
    gOriginalSuperview = nil;
    THSXLog(@"HOME 已还原首页");
}

+ (UIViewController *)findHomeViewControllerFrom:(UIViewController *)vc depth:(NSInteger)depth {
    if (!vc || depth > 10) return nil;
    if ([THSXNameOf(vc).lowercaseString containsString:@"homepage"]) return vc;
    UIViewController *r = [self findHomeViewControllerFrom:vc.presentedViewController depth:depth + 1];
    if (r) return r;
    for (UIViewController *child in vc.childViewControllers) {
        r = [self findHomeViewControllerFrom:child depth:depth + 1];
        if (r) return r;
    }
    return nil;
}

#pragma mark - 诊断

+ (NSString *)diagnoseText {
    NSMutableString *sb = [NSMutableString string];
    [sb appendFormat:@"=== 首页宫格诊断 ===\n"];
    [sb appendFormat:@"精简开关=%d 行数=%ld\n", [self enabled], (long)[self rows]];

    UIWindow *key = [THSXDiag keyWindow];
    UIViewController *page = [self findHomeViewControllerFrom:key.rootViewController depth:0];
    [sb appendFormat:@"首页 VC=%@\n", THSXNameOf(page)];

    UICollectionView *grid = nil;
    if (page) grid = THSXFindGrid(page.view, 0);
    if (!grid) {
        [sb appendString:@"没找到宫格（可能不在首页）\n"];
        return sb;
    }

    UIView *gridView = grid.superview;
    UIViewController *gridVC = THSXViewControllerFor(gridView);
    [sb appendFormat:@"宫格=%@ frame=[%.1f,%.1f %.1fx%.1f] scroll=%d\n",
     THSXNameOf(grid), grid.frame.origin.x, grid.frame.origin.y,
     grid.frame.size.width, grid.frame.size.height, (int)grid.scrollEnabled];
    [sb appendFormat:@"宫格 VC=%@\n", THSXNameOf(gridVC)];
    [sb appendFormat:@"父视图=%@ frame=[%.1f,%.1f %.1fx%.1f]\n",
     THSXNameOf(gridView), gridView.frame.origin.x, gridView.frame.origin.y,
     gridView.frame.size.width, gridView.frame.size.height];
    [sb appendFormat:@"item 数=%ld 可见 cell=%lu\n",
     (long)THSXGridItemCount(grid), (unsigned long)grid.visibleCells.count];
    [sb appendFormat:@"布局=%@\n", THSXNameOf(grid.collectionViewLayout)];
    if ([grid.collectionViewLayout isKindOfClass:[UICollectionViewFlowLayout class]]) {
        UICollectionViewFlowLayout *f = (UICollectionViewFlowLayout *)grid.collectionViewLayout;
        [sb appendFormat:@"  itemSize=%.1fx%.1f lineSpacing=%.1f interItem=%.1f inset=(%.1f,%.1f,%.1f,%.1f)\n",
         f.itemSize.width, f.itemSize.height, f.minimumLineSpacing, f.minimumInteritemSpacing,
         f.sectionInset.top, f.sectionInset.left, f.sectionInset.bottom, f.sectionInset.right];
    }
    [sb appendFormat:@"contentSize=%.1fx%.1f\n", grid.contentSize.width, grid.contentSize.height];

    // 深层限制：HXFeedAppCloudCacheManager._maxGridCount（getMyShowAppArr 会砍掉尾部）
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
            [sb appendFormat:@"缓存管理器 maxGridCount=%ld myAppShowArr=%ld 期望格子数=%ld\n",
             maxCount, (long)[arr count], (long)[self desiredMaxCells]];
        }
    }
    [sb appendFormat:@"首页 view frame=[%.1f,%.1f %.1fx%.1f]\n",
     page.view.frame.origin.x, page.view.frame.origin.y,
     page.view.frame.size.width, page.view.frame.size.height];

    // 宫格里的标题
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

#pragma mark - 看护（首页随时可能被 App 重新布局）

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

    UIView *tray = [page.view viewWithTag:THSX_TRAY_TAG];
    CGFloat expect = [self trayHeightForGrid:grid];
    CGFloat wantY = page.view.bounds.size.height - expect;
    BOOL ok = (tray && grid.superview == tray && tray.superview == page.view &&
               fabs(tray.frame.size.height - expect) < 1.0 &&
               fabs(tray.frame.origin.y - wantY) < 1.0);
    if (ok) {
        for (UIView *sub in page.view.subviews) {
            if (sub != tray && !sub.hidden) sub.hidden = YES;
        }
        return;
    }
    [self applyToPage:page grid:grid];
}

@end
