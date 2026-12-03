//
//  THSXHQ.m
//

#import "THSXHQ.h"
#import "THSXDiag.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

static dispatch_source_t gWatchTimer = nil;
static BOOL gDefaultTabApplied = NO;
static NSTimeInterval gStartTime = 0;
static NSInteger gHiddenCards = 0;
static NSInteger gTickCount = 0;

@interface THSXHQ ()
+ (NSString *)tabBarMode;
+ (BOOL)containsTabItem:(UIView *)view depth:(NSInteger)depth;
+ (void)setItemContentHidden:(BOOL)hidden inView:(UIView *)view depth:(NSInteger)depth;
+ (UIView *)tabBarViewOf:(UIViewController *)tabVC;
+ (void)applyVisibilityIn:(UIView *)view depth:(NSInteger)depth;
+ (void)applyTabBarItemVisibility;
+ (void)applyTabBarAppearance;
+ (void)clearBarBackground:(UIView *)bar;
+ (void)applyBottomInsetIn:(UIView *)view barHeight:(CGFloat)barH depth:(NSInteger)depth;
+ (void)applyContentInsetFor:(UITabBarController *)tc;
+ (void)extendChildViewsIn:(UITabBarController *)tc;
+ (void)installSwipeOnBar:(UIView *)bar;
+ (void)onSwipe:(UISwipeGestureRecognizer *)g;
+ (NSInteger)indexOfTabContaining:(NSString *)text in:(NSArray *)vcs;
@end

// 底部留给 Home 指示条的高度：这个范围内的滑动不拦，交给系统
static CGFloat THSXSwipeReservedBottomHQ(void) {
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
    CGFloat reserved = THSXSwipeReservedBottomHQ();
    if (reserved > 0 && p.y > view.bounds.size.height - reserved) return NO;
    return YES;
}

@end

@implementation THSXHQ

#pragma mark - 工具

static UIView *THSXAncestorNamed(UIView *view, NSString *fragment) {
    UIView *p = view;
    NSInteger guard = 0;
    while (p && guard++ < 40) {
        if ([THSXNameOf(p) containsString:fragment]) return p;
        p = p.superview;
    }
    return nil;
}

static UIViewController *THSXFindTabController(UIViewController *vc, NSInteger depth) {
    if (!vc || depth > 10) return nil;
    if ([vc isKindOfClass:NSClassFromString(@"TabBarControllerEx")]) return vc;
    if ([vc isKindOfClass:[UITabBarController class]]) return vc;
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *r = THSXFindTabController(child, depth + 1);
        if (r) return r;
    }
    return nil;
}

#pragma mark - 底栏：只隐藏格子视图

static NSString *THSXTabConfigDir(void) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    NSString *dir = [doc stringByAppendingPathComponent:@"THSX"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return dir;
}

static NSArray<NSString *> *THSXKeepTitlesHQ(void) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *path = [THSXTabConfigDir() stringByAppendingPathComponent:@"keep-tabs.txt"];
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (content.length) {
        for (NSString *line in [content componentsSeparatedByString:@"\n"]) {
            NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!t.length || [t hasPrefix:@"#"]) continue;
            [out addObject:t];
        }
    }
    if (out.count == 0) [out addObjectsFromArray:@[@"行情", @"自选", @"交易"]];
    return out;
}

static BOOL THSXTitleMatchesHQ(NSString *title, NSArray<NSString *> *whitelist) {
    if (!title.length) return NO;
    for (NSString *w in whitelist) {
        if ([title isEqualToString:w] || [title containsString:w]) return YES;
    }
    return NO;
}

static NSString *THSXLabelTextInHQ(UIView *view, NSInteger depth) {
    if (!view || depth > 5) return nil;
    if ([view isKindOfClass:[UILabel class]] && ((UILabel *)view).text.length) {
        return ((UILabel *)view).text;
    }
    for (UIView *sub in view.subviews) {
        NSString *t = THSXLabelTextInHQ(sub, depth + 1);
        if (t.length) return t;
    }
    return nil;
}

+ (NSInteger)indexOfTabContaining:(NSString *)text in:(NSArray *)vcs {
    for (NSUInteger i = 0; i < vcs.count; i++) {
        id vc = vcs[i];
        if (![vc isKindOfClass:[UIViewController class]]) continue;
        NSString *title = ((UIViewController *)vc).tabBarItem.title ?: ((UIViewController *)vc).title;
        if ([title isKindOfClass:[NSString class]] && [title containsString:text]) return (NSInteger)i;
    }
    return -1;
}

+ (void)applyVisibilityIn:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 4) return;
    NSString *name = THSXNameOf(view);
    if ([name containsString:@"TabBarItemView"] || [name containsString:@"CustomTabBarItemView"]) {
        NSString *title = THSXLabelTextInHQ(view, 0);
        BOOL keep = THSXTitleMatchesHQ(title ?: @"", THSXKeepTitlesHQ());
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
    UIWindow *key = [THSXDiag keyWindow];
    if (!key) return;
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
    if (!tabVC) return;

    UIView *bar = nil;
    SEL sel = NSSelectorFromString(@"tabView");
    if ([tabVC respondsToSelector:sel]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        bar = fn(tabVC, sel);
    }
    if (![bar isKindOfClass:[UIView class]] || bar.bounds.size.height < 20) bar = tabVC.view;
    [self applyVisibilityIn:bar depth:0];
}

#pragma mark - 底栏外观（透明 / 全隐藏）

+ (NSString *)tabBarMode {
    NSString *path = [THSXTabConfigDir() stringByAppendingPathComponent:@"tabbar.txt"];
    NSString *s = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    s = [[s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if (!s.length) return @"hidden";
    return s;
}

+ (BOOL)containsTabItem:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 4) return NO;
    NSString *name = THSXNameOf(view);
    if ([name containsString:@"TabBarItemView"] || [name containsString:@"CustomTabBarItemView"]) return YES;
    for (UIView *sub in view.subviews) {
        if ([self containsTabItem:sub depth:depth + 1]) return YES;
    }
    return NO;
}

+ (void)setItemContentHidden:(BOOL)hidden inView:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 4) return;
    NSString *name = THSXNameOf(view);
    if ([name containsString:@"TabBarItemView"] || [name containsString:@"CustomTabBarItemView"]) {
        if (hidden && view.backgroundColor && ![view.backgroundColor isEqual:[UIColor clearColor]]) {
            view.backgroundColor = [UIColor clearColor];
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

+ (UIView *)tabBarViewOf:(UIViewController *)tabVC {
    if (!tabVC) return nil;
    UIView *bar = nil;
    SEL sel = NSSelectorFromString(@"tabView");
    if ([tabVC respondsToSelector:sel]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        bar = fn(tabVC, sel);
    }
    if (![bar isKindOfClass:[UIView class]] || bar.bounds.size.height < 20) bar = tabVC.view;
    return bar;
}

+ (void)applyTabBarAppearance {
    NSString *mode = [self tabBarMode];
    if ([mode isEqualToString:@"normal"]) return;

    UIWindow *key = [THSXDiag keyWindow];
    if (!key) return;
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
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
                if (!sub.hidden) sub.hidden = YES;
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
        UITabBar *std = tc.tabBar;
        if (std) {
            if (std.backgroundImage.size.height > 0) std.backgroundImage = [UIImage new];
            if (std.shadowImage.size.height > 0) std.shadowImage = [UIImage new];
            std.translucent = YES;
            std.backgroundColor = [UIColor clearColor];
            std.barTintColor = nil;
            std.opaque = NO;
        }
        [self applyContentInsetFor:tc];
    }
}

#pragma mark - 底部滚动余量（底栏透明但仍然拦触摸）

+ (void)applyBottomInsetIn:(UIView *)view barHeight:(CGFloat)barH depth:(NSInteger)depth {
    if (!view || depth > 10) return;
    if ([view isKindOfClass:[UIScrollView class]]) {
        UIScrollView *sv = (UIScrollView *)view;
        if (sv.bounds.size.height > 200) {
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

+ (void)applyContentInsetFor:(UITabBarController *)tc {
    UIView *bar = [self tabBarViewOf:tc];
    CGFloat barH = (bar && bar.bounds.size.height > 20) ? bar.bounds.size.height : 0;
    if (barH <= 0) return;

    NSMutableArray<UIViewController *> *targets = [NSMutableArray array];
    if (tc.selectedViewController) [targets addObject:tc.selectedViewController];
    for (UIViewController *child in tc.viewControllers) {
        if (child != tc.selectedViewController) [targets addObject:child];
    }
    for (UIViewController *vc in targets) {
        if (!vc.isViewLoaded) continue;
        [self applyBottomInsetIn:vc.view barHeight:barH depth:0];
    }
}

+ (void)clearBarBackground:(UIView *)bar {
    if (!bar) return;
    BOOL dirty = NO;
    if (![bar.backgroundColor isEqual:[UIColor clearColor]]) {
        bar.backgroundColor = [UIColor clearColor];
        dirty = YES;
    }
    if (bar.opaque) { bar.opaque = NO; dirty = YES; }
    if (bar.layer.backgroundColor != NULL) { bar.layer.backgroundColor = NULL; dirty = YES; }
    if ([bar respondsToSelector:NSSelectorFromString(@"backgroundImage")]) {
        @try {
            id img = [bar valueForKey:@"backgroundImage"];
            if (img) { [bar setValue:nil forKey:@"backgroundImage"]; dirty = YES; }
        } @catch (NSException *e) {}
    }
    if (dirty) THSXLog(@"TAB 底栏背景已清空（%@）", THSXNameOf(bar));
}

+ (void)extendChildViewsIn:(UITabBarController *)tc {
    CGRect b = tc.view.bounds;
    if (b.size.height < 100) return;
    for (UIViewController *child in tc.viewControllers) {
        if (!child.isViewLoaded) continue;
        UIView *v = child.view;
        if (fabs(v.frame.size.height - b.size.height) < 0.5) continue;
        v.frame = b;
        v.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        THSXLog(@"TAB 页面延伸到底部 %.0f（%@）", b.size.height, THSXNameOf(child));
    }
}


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
    THSXLog(@"TAB 已在底栏安装左右滑动切页（底部 %.0fpt 留给 Home 手势）", THSXSwipeReservedBottomHQ());
}

+ (void)onSwipe:(UISwipeGestureRecognizer *)g {
    UIWindow *key = [THSXDiag keyWindow];
    if (!key) return;
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
    if (![tabVC isKindOfClass:[UITabBarController class]]) return;

    UITabBarController *tc = (UITabBarController *)tabVC;
    NSArray<UIViewController *> *vcs = tc.viewControllers;
    NSArray<NSString *> *keep = THSXKeepTitlesHQ();

    NSMutableArray<NSNumber *> *visible = [NSMutableArray array];
    for (NSUInteger i = 0; i < vcs.count; i++) {
        NSString *title = vcs[i].tabBarItem.title ?: vcs[i].title;
        if (THSXTitleMatchesHQ(title ?: @"", keep)) [visible addObject:@(i)];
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

#pragma mark - 行情页清理

+ (void)cleanView:(UIView *)view {
    // 目前不做任何隐藏：之前按 ShortcutsList / 文本定位都会误伤（板块掘金 / 大盘卡片）。
    // 等拿到"行情页卡片清单"确认目标节点后，再按精确规则实现。
    (void)view;
}

+ (void)cleanNow {
    UIWindow *key = [THSXDiag keyWindow];
    if (!key) return;
    [self cleanView:key];
}

#pragma mark - 默认自选页

+ (void)applyDefaultTabIfNeeded {
    if (gDefaultTabApplied) return;
    // 只在启动后 12 秒内校正，避免用户手动切到行情又被拉回去
    if (gStartTime > 0 && [NSDate timeIntervalSinceReferenceDate] - gStartTime > 12.0) {
        gDefaultTabApplied = YES;
        return;
    }
    UIWindow *key = [THSXDiag keyWindow];
    if (!key) return;
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
    if (!tabVC || ![tabVC isKindOfClass:[UITabBarController class]]) return;

    UITabBarController *tc = (UITabBarController *)tabVC;
    NSArray<UIViewController *> *vcs = tc.viewControllers;
    if (vcs.count < 2) return;

    for (NSUInteger i = 0; i < vcs.count; i++) {
        UIViewController *vc = vcs[i];
        NSString *title = vc.tabBarItem.title;
        if (!title.length) title = vc.title;
        if (![title isKindOfClass:[NSString class]] || ![title containsString:@"自选"]) continue;

        if (tc.selectedIndex == i) {
            gDefaultTabApplied = YES;
            THSXLog(@"TAB 已经在自选页（index=%lu）", (unsigned long)i);
            return;
        }
        [tc setSelectedIndex:i];
        THSXLog(@"TAB 默认切到自选页（index=%lu）", (unsigned long)i);
        return;
    }
}

#pragma mark - 入口

+ (void)startWatching {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            gStartTime = [NSDate timeIntervalSinceReferenceDate];
            if (gWatchTimer) return;
            gWatchTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(gWatchTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                                      (uint64_t)(0.4 * NSEC_PER_SEC),
                                      (uint64_t)(0.1 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gWatchTimer, ^{
                [self applyDefaultTabIfNeeded];
                [self applyTabBarItemVisibility];
                [self applyTabBarAppearance];
                gTickCount++;
                if (gTickCount % 2 == 0) [self cleanNow];   // 清卡片约 0.8s 一次
            });
            dispatch_resume(gWatchTimer);
        });
    });
}

@end
