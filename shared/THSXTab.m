//
//  THSXTab.m
//  底栏：只隐藏不在白名单的「格子视图」，VC 数组保持原样（下标与 App 一致）
//

#import "THSXTab.h"
#import "THSXCore.h"
#import "THSXTools.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

static BOOL gDefaultTabApplied = NO;
static __weak UITabBarController *gTabController = nil;

@interface THSXTab ()
+ (NSString *)tabBarMode;
+ (BOOL)containsTabItem:(UIView *)view depth:(NSInteger)depth;
+ (void)setItemContentHidden:(BOOL)hidden inView:(UIView *)view depth:(NSInteger)depth;
+ (void)applyVisibilityIn:(UIView *)view depth:(NSInteger)depth;
+ (UIView *)tabBarViewOf:(UIViewController *)tabVC;
+ (void)clearBarBackground:(UIView *)bar;
+ (void)applyBottomInsetIn:(UIView *)view barHeight:(CGFloat)barH depth:(NSInteger)depth;
+ (BOOL)isHorizontalPager:(UIScrollView *)sv;
+ (BOOL)isPushedNav:(UIViewController *)vc;
+ (void)applyContentInsetFor:(UITabBarController *)tc;
+ (void)installSwipeOnBar:(UIView *)bar;
+ (void)onSwipe:(UISwipeGestureRecognizer *)g;
@end

// 底部留给 Home 指示条的高度：这个范围内的滑动不拦，交给系统
static CGFloat THSXSwipeReservedBottom(void) {
    static CGFloat cached = -1;
    static NSTimeInterval cachedAt = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (cached >= 0 && now - cachedAt < 2.0) return cached;

    CGFloat reserved = 44.0;
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    NSString *path = [[doc stringByAppendingPathComponent:@"THSX"] stringByAppendingPathComponent:@"swipe-bottom.txt"];
    NSString *cfg = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (cfg.length) {
        CGFloat x = [[cfg stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] floatValue];
        if (x >= 0 && x <= 120) reserved = x;
    }
    cached = reserved;
    cachedAt = now;
    return reserved;
}

@interface THSXSwipeGate : NSObject <UIGestureRecognizerDelegate>
+ (instancetype)shared;
@end

@implementation THSXSwipeGate

+ (instancetype)shared {
    static THSXSwipeGate *gate = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ gate = [[THSXSwipeGate alloc] init]; });
    return gate;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    UIView *view = g.view;
    if (!view) return YES;
    CGPoint p = [touch locationInView:view];
    CGFloat reserved = THSXSwipeReservedBottom();
    if (reserved > 0 && p.y > view.bounds.size.height - reserved) return NO;   // 交给 Home 手势
    return YES;
}

@end

@implementation THSXTab

#pragma mark - 白名单

static NSString *THSXConfigDir(void) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    NSString *dir = [doc stringByAppendingPathComponent:@"THSX"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return dir;
}

+ (NSArray<NSString *> *)keepTitles {
    static NSArray<NSString *> *cached = nil;
    static NSTimeInterval cachedAt = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (cached && now - cachedAt < 2.0) return cached;

    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *path = [THSXConfigDir() stringByAppendingPathComponent:@"keep-tabs.txt"];
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (content.length) {
        for (NSString *line in [content componentsSeparatedByString:@"\n"]) {
            NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!t.length || [t hasPrefix:@"#"]) continue;
            [out addObject:t];
        }
    }
    if (out.count == 0) {
        [out addObjectsFromArray:@[@"行情", @"自选", @"交易"]];
    }
    cached = [out copy];
    cachedAt = now;
    return cached;
}

static BOOL THSXTitleMatches(NSString *title, NSArray<NSString *> *whitelist) {
    if (!title.length) return NO;
    for (NSString *w in whitelist) {
        if ([title isEqualToString:w]) return YES;
        if ([title containsString:w]) return YES;
    }
    return NO;
}

static NSString *THSXLabelTextIn(UIView *view, NSInteger depth) {
    if (!view || depth > 5) return nil;
    if ([view isKindOfClass:[UILabel class]] && ((UILabel *)view).text.length) {
        return ((UILabel *)view).text;
    }
    for (UIView *sub in view.subviews) {
        NSString *t = THSXLabelTextIn(sub, depth + 1);
        if (t.length) return t;
    }
    return nil;
}

+ (UIView *)tabBarViewOf:(UIViewController *)tabVC {
    if (!tabVC) return nil;
    SEL sel = NSSelectorFromString(@"tabView");
    if ([tabVC respondsToSelector:sel]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        UIView *bar = fn(tabVC, sel);
        if ([bar isKindOfClass:[UIView class]] && bar.bounds.size.height > 20) return bar;
    }
    return tabVC.view;
}

#pragma mark - 只隐藏格子（不动 VC 数组）

static BOOL THSXIsTabItemView(UIView *view) {
    NSString *name = NSStringFromClass([view class]);
    return [name containsString:@"TabBarItemView"] || [name containsString:@"CustomTabBarItemView"];
}

+ (void)applyVisibilityIn:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 4) return;
    if (THSXIsTabItemView(view)) {
        NSString *title = THSXLabelTextIn(view, 0);
        BOOL keep = THSXTitleMatches(title ?: @"", [self keepTitles]);
        if (view.hidden == keep) {
            view.hidden = !keep;
            THSXLog(@"TAB 格子「%@」%@", title ?: @"?", keep ? @"显示" : @"隐藏");
        }
        return;
    }
    for (UIView *sub in view.subviews) {
        [self applyVisibilityIn:sub depth:depth + 1];
    }
}

+ (void)applyTabBarItemVisibility {
    UIViewController *tabVC = gTabController;
    if (!tabVC) {
        UIWindow *key = THSXKeyWindow();
        if (!key) return;
        tabVC = THSXFindTabController(key.rootViewController, 0);
        if ([tabVC isKindOfClass:[UITabBarController class]]) gTabController = (UITabBarController *)tabVC;
    }
    if (!tabVC) return;
    UIView *bar = [self tabBarViewOf:tabVC];
    if (!bar) return;
    [self applyVisibilityIn:bar depth:0];
}

#pragma mark - 底栏外观（透明 / 全隐藏）

+ (NSString *)tabBarMode {
    static NSString *cached = nil;
    static NSTimeInterval cachedAt = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (cached && now - cachedAt < 2.0) return cached;

    NSString *path = [THSXConfigDir() stringByAppendingPathComponent:@"tabbar.txt"];
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    s = [[s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (!s.length) s = @"hidden";
    cached = [s copy];
    cachedAt = now;
    return cached;
}

+ (BOOL)containsTabItem:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 4) return NO;
    if (THSXIsTabItemView(view)) return YES;
    for (UIView *sub in view.subviews) {
        if ([self containsTabItem:sub depth:depth + 1]) return YES;
    }
    return NO;
}

/// 把格子的图标/文字藏起来，但格子本身继续可点（UIControl 不动）
+ (void)setItemContentHidden:(BOOL)hidden inView:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 4) return;
    if (THSXIsTabItemView(view)) {
        if (hidden && view.backgroundColor && ![view.backgroundColor isEqual:[UIColor clearColor]]) {
            view.backgroundColor = [UIColor clearColor];   // 选中态底色也一起清掉
        }
        for (UIView *sub in view.subviews) {
            if ([sub isKindOfClass:[UIControl class]]) continue;
            if (sub.hidden != hidden) sub.hidden = hidden;
        }
        return;
    }
    for (UIView *sub in view.subviews) {
        [self setItemContentHidden:hidden inView:sub depth:depth + 1];
    }
}

/// 横向翻页容器（详情页的 80 页股票横滑容器、行情页 7 页横滑容器等）：
/// 它们的 cell 撑满整屏，给它们加 contentInset.bottom 会让 App 的布局把整页在缩小后的
/// 可视区里垂直居中，整页上移 inset/2（83/2≈42pt），底部露出一条 homebar 高度的空白。
+ (BOOL)isHorizontalPager:(UIScrollView *)sv {
    if (!sv) return NO;
    if (sv.contentSize.width > sv.bounds.size.width + 20.0) return YES;
    if ([sv isKindOfClass:[UICollectionView class]]) {
        id layout = ((UICollectionView *)sv).collectionViewLayout;
        if ([layout isKindOfClass:[UICollectionViewFlowLayout class]] &&
            ((UICollectionViewFlowLayout *)layout).scrollDirection == UICollectionViewScrollDirectionHorizontal) {
            return YES;
        }
    }
    return NO;
}

+ (void)applyBottomInsetIn:(UIView *)view barHeight:(CGFloat)barH depth:(NSInteger)depth {
    if (!view || depth > 10) return;
    if ([view isKindOfClass:[UIScrollView class]]) {
        UIScrollView *sv = (UIScrollView *)view;
        // 只处理页面主滚动视图，跳过横向轮播/横向翻页容器
        if (sv.bounds.size.height > 200 && ![self isHorizontalPager:sv]) {
            if (sv.contentInset.bottom < barH) {
                UIEdgeInsets in = sv.contentInset;
                in.bottom = barH;
                sv.contentInset = in;
            }
            if (sv.scrollIndicatorInsets.bottom < barH) {
                UIEdgeInsets in = sv.scrollIndicatorInsets;
                in.bottom = barH;
                sv.scrollIndicatorInsets = in;
            }
        }
    }
    for (UIView *sub in view.subviews) {
        [self applyBottomInsetIn:sub barHeight:barH depth:depth + 1];
    }
}

+ (BOOL)isPushedNav:(UIViewController *)vc {
    if (!vc) return NO;
    NSArray *vcs = nil;
    if ([vc isKindOfClass:[UINavigationController class]]) {
        vcs = ((UINavigationController *)vc).viewControllers;
    } else if ([vc respondsToSelector:@selector(viewControllers)]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        id r = fn(vc, @selector(viewControllers));
        if ([r isKindOfClass:[NSArray class]]) vcs = (NSArray *)r;
    }
    return vcs.count > 1;
}

+ (void)applyContentInsetFor:(UITabBarController *)tc {
    UIView *bar = [self tabBarViewOf:tc];
    CGFloat barH = (bar && bar.bounds.size.height > 20) ? bar.bounds.size.height : 0;
    if (barH <= 0) return;

    NSMutableArray<UIViewController *> *targets = [NSMutableArray array];
    if (tc.selectedViewController) [targets addObject:tc.selectedViewController];
    for (UIViewController *child in tc.viewControllers) {
        if (child == tc.selectedViewController) continue;
        [targets addObject:child];
    }
    for (UIViewController *vc in targets) {
        if (!vc.isViewLoaded) continue;
        // 导航栈里 push 了详情页等子页面时跳过：App 在这些页面会自己把主底栏隐藏，
        // 不需要给它们补 83pt 余量；而且这些页面里有横滑分页容器，加 inset 会把整页顶上去。
        if ([self isPushedNav:vc]) continue;
        [self applyBottomInsetIn:vc.view barHeight:barH depth:0];
    }
}

+ (void)applyTabBarAppearance {
    UIViewController *tabVC = gTabController;
    if (!tabVC) {
        UIWindow *key = THSXKeyWindow();
        if (!key) return;
        tabVC = THSXFindTabController(key.rootViewController, 0);
        if ([tabVC isKindOfClass:[UITabBarController class]]) gTabController = (UITabBarController *)tabVC;
    }
    if (!tabVC) return;
    [self applyTabBarAppearanceFor:tabVC];
}

+ (void)applyTabBarAppearanceFor:(UIViewController *)tabVC {
    NSString *mode = [self tabBarMode];
    if ([mode isEqualToString:@"normal"]) return;
    if (!tabVC) return;

    UIView *bar = [self tabBarViewOf:tabVC];
    if (bar) {
        [self clearBarBackground:bar];

        for (UIView *sub in bar.subviews) {
            if ([sub isKindOfClass:[UIControl class]]) continue;
            if ([self containsTabItem:sub depth:0]) continue;
            if ([sub isKindOfClass:[UIImageView class]] || [sub isKindOfClass:[UIVisualEffectView class]]) {
                if (!sub.hidden) sub.hidden = YES;
            } else if (sub.bounds.size.height > 0 && sub.bounds.size.height < 3.0) {
                if (!sub.hidden) sub.hidden = YES;      // 顶部分割线
            } else {
                sub.backgroundColor = [UIColor clearColor];
                sub.opaque = NO;
            }
        }

        BOOL hideIcons = [mode isEqualToString:@"hidden"];
        [self setItemContentHidden:hideIcons inView:bar depth:0];
        [self installSwipeOnBar:bar];
    }

    if ([tabVC isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tc = (UITabBarController *)tabVC;

        // 标准 UITabBar 也彻底清掉（有的页面会把它重新显示出来）
        UITabBar *std = tc.tabBar;
        if (std) {
            if (std.backgroundImage.size.height > 0) std.backgroundImage = [UIImage new];
            if (std.shadowImage.size.height > 0) std.shadowImage = [UIImage new];
            std.translucent = YES;
            std.backgroundColor = [UIColor clearColor];
            std.barTintColor = nil;
            std.opaque = NO;
        }

        // 给页面主滚动视图补底部余量：底栏虽然透明，但那一 83pt 依然拦触摸
        [self applyContentInsetFor:tc];
    }
}

+ (void)clearBarBackground:(UIView *)bar {
    if (!bar) return;
    BOOL dirty = NO;
    if (![bar.backgroundColor isEqual:[UIColor clearColor]]) {
        bar.backgroundColor = [UIColor clearColor];
        dirty = YES;
    }
    if (bar.opaque) {
        bar.opaque = NO;
        dirty = YES;
    }
    if (bar.layer.backgroundColor != NULL) {
        bar.layer.backgroundColor = NULL;
        dirty = YES;
    }
    // 有些自定义底栏把背景图放在 KVC 属性上
    if ([bar respondsToSelector:NSSelectorFromString(@"backgroundImage")]) {
        @try {
            id img = [bar valueForKey:@"backgroundImage"];
            if (img) {
                [bar setValue:nil forKey:@"backgroundImage"];
                dirty = YES;
            }
        } @catch (NSException *e) {}
    }
    if (dirty) THSXLog(@"TAB 底栏背景已清空（%@）", THSXNameOf(bar));
}


#pragma mark - 左右滑动切页


+ (void)installSwipeOnBar:(UIView *)bar {
    if (!bar) return;
    static const void *kSwipeKey = &kSwipeKey;
    if (objc_getAssociatedObject(bar, kSwipeKey)) return;

    UISwipeGestureRecognizer *left = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(onSwipe:)];
    left.direction = UISwipeGestureRecognizerDirectionLeft;
    left.cancelsTouchesInView = NO;
    left.delegate = [THSXSwipeGate shared];
    [bar addGestureRecognizer:left];

    UISwipeGestureRecognizer *right = [[UISwipeGestureRecognizer alloc] initWithTarget:self action:@selector(onSwipe:)];
    right.direction = UISwipeGestureRecognizerDirectionRight;
    right.cancelsTouchesInView = NO;
    right.delegate = [THSXSwipeGate shared];
    [bar addGestureRecognizer:right];

    objc_setAssociatedObject(bar, kSwipeKey, @(YES), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    THSXLog(@"TAB 已在底栏安装左右滑动切页（底部 %.0fpt 留给 Home 手势）", THSXSwipeReservedBottom());
}

+ (void)onSwipe:(UISwipeGestureRecognizer *)g {
    UIWindow *key = THSXKeyWindow();
    if (!key) return;
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
    if (![tabVC isKindOfClass:[UITabBarController class]]) return;

    UITabBarController *tc = (UITabBarController *)tabVC;
    NSArray<UIViewController *> *vcs = tc.viewControllers;
    NSArray<NSString *> *keep = [self keepTitles];

    NSMutableArray<NSNumber *> *visible = [NSMutableArray array];
    for (NSUInteger i = 0; i < vcs.count; i++) {
        NSString *title = vcs[i].tabBarItem.title ?: vcs[i].title;
        if (THSXTitleMatches(title ?: @"", keep)) [visible addObject:@(i)];
    }
    if (visible.count < 2) return;

    NSInteger cur = (NSInteger)tc.selectedIndex;
    NSInteger pos = (NSInteger)[visible indexOfObject:@(cur)];
    if (pos == NSNotFound) pos = 0;

    NSInteger next = (g.direction == UISwipeGestureRecognizerDirectionRight) ? pos - 1 : pos + 1;
    if (next < 0) next = (NSInteger)visible.count - 1;
    if (next >= (NSInteger)visible.count) next = 0;

    NSUInteger target = visible[(NSUInteger)next].unsignedIntegerValue;
    THSXLog(@"TAB 滑动切页 %ld -> %lu", (long)cur, (unsigned long)target);
    tc.selectedIndex = target;
}

+ (NSInteger)indexOfTabContaining:(NSString *)text in:(NSArray<UIViewController *> *)vcs {    for (NSUInteger i = 0; i < vcs.count; i++) {
        UIViewController *vc = vcs[i];
        NSString *title = vc.tabBarItem.title ?: vc.title;
        if ([title isKindOfClass:[NSString class]] && [title containsString:text]) return (NSInteger)i;
    }
    return -1;
}

#pragma mark - 默认页与事件驱动（无常驻定时器）

static BOOL gStartupGuardScheduled = NO;

+ (void)forceSelectZiXuanOn:(UITabBarController *)tc {
    if (!tc) return;
    NSArray<UIViewController *> *vcs = tc.viewControllers;
    if (vcs.count < 2) return;

    NSInteger idx = [self indexOfTabContaining:@"自选" in:vcs];
    if (idx < 0) return;
    if ((NSInteger)tc.selectedIndex == idx) {
        gDefaultTabApplied = YES;
        return;
    }
    [tc setSelectedIndex:(NSUInteger)idx];
    if ([tc respondsToSelector:NSSelectorFromString(@"hx_selectTabAtIndex:")]) {
        void (*fn)(id, SEL, long) = (void (*)(id, SEL, long))objc_msgSend;
        fn(tc, NSSelectorFromString(@"hx_selectTabAtIndex:"), (long)idx);
    }
    THSXLog(@"TAB 切到自选页（index=%ld）", (long)idx);
}

+ (void)onTabControllerReady:(UITabBarController *)tc {
    if (THSXDisabled() || !tc) return;
    gTabController = tc;
    [self forceSelectZiXuanOn:tc];
    [self onTabControllerLayout:tc];
}

+ (void)onTabControllerAppear:(UITabBarController *)tc {
    if (THSXDisabled() || !tc) return;
    gTabController = tc;
    if (!gStartupGuardScheduled) {
        gStartupGuardScheduled = YES;
        // 同花顺启动后 0.3~1.5s 内可能自行恢复上次 Tab，这里在冷启动短窗口补 3 次校验（不常驻）
        [self forceSelectZiXuanOn:tc];
        [THSXTools jumpToHoldingsOnLaunch];
        [THSXTools triggerBackgroundTradeAutoLogin];
        __weak UITabBarController *weakTC = tc;
        NSArray<NSNumber *> *delays = @[@0.25, @0.7, @1.3];
        for (NSNumber *d in delays) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                UITabBarController *strongTC = weakTC;
                if (!strongTC) return;
                [self forceSelectZiXuanOn:strongTC];
                [self onTabControllerLayout:strongTC];
            });
        }
    }
}

+ (void)onTabControllerLayout:(UITabBarController *)tc {
    if (THSXDisabled() || !tc) return;
    gTabController = tc;
    UIView *bar = [self tabBarViewOf:tc];
    if (bar) [self applyVisibilityIn:bar depth:0];
    [self applyTabBarAppearanceFor:tc];
}

+ (BOOL)isCurrentTabContaining:(NSString *)keyword {
    if (!keyword.length) return NO;
    UITabBarController *tc = gTabController;
    if (!tc) {
        UIWindow *key = THSXKeyWindow();
        if (!key) return NO;
        UIViewController *found = THSXFindTabController(key.rootViewController, 0);
        if ([found isKindOfClass:[UITabBarController class]]) {
            tc = (UITabBarController *)found;
            gTabController = tc;
        }
    }
    if (!tc) return NO;
    NSArray<UIViewController *> *vcs = tc.viewControllers;
    NSInteger kwIdx = [self indexOfTabContaining:keyword in:vcs];
    if (kwIdx >= 0 && (NSInteger)tc.selectedIndex == kwIdx) return YES;

    UIViewController *sel = tc.selectedViewController;
    if (!sel) return NO;
    NSString *title = sel.tabBarItem.title ?: sel.title;
    if (!title.length && [sel isKindOfClass:[UINavigationController class]]) {
        UIViewController *top = ((UINavigationController *)sel).topViewController;
        title = top.title;
        if ([keyword isEqualToString:@"行情"] && top) {
            NSString *cls = NSStringFromClass([top class]);
            if ([cls containsString:@"HXHQ"] || [cls containsString:@"HQMarket"]) return YES;
        }
    }
    return [title isKindOfClass:[NSString class]] && [title containsString:keyword];
}

+ (void)startWatching {
    if (THSXDisabled()) return;
    [self startDefaultTabWatching];
}

+ (void)startDefaultTabWatching {
    if (THSXDisabled()) return;
    // 兜底执行一次（以防 TabBarControllerEx 已在注入前完成创建），之后完全由 hook 事件驱动
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *key = THSXKeyWindow();
        if (!key) return;
        UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
        if ([tabVC isKindOfClass:[UITabBarController class]]) {
            [self onTabControllerAppear:(UITabBarController *)tabVC];
        }
    });
}

@end
