//
//  THSXTab.m
//  底栏：只隐藏不在白名单的「格子视图」，VC 数组保持原样（下标与 App 一致）
//

#import "THSXTab.h"
#import "THSXCore.h"
#import <objc/message.h>

static dispatch_source_t gTabTimer = nil;
static BOOL gDefaultTabApplied = NO;
static NSTimeInterval gStartTime = 0;

@interface THSXTab ()
+ (NSString *)tabBarMode;
+ (BOOL)containsTabItem:(UIView *)view depth:(NSInteger)depth;
+ (void)setItemContentHidden:(BOOL)hidden inView:(UIView *)view depth:(NSInteger)depth;
+ (void)applyVisibilityIn:(UIView *)view depth:(NSInteger)depth;
+ (UIView *)tabBarViewOf:(UIViewController *)tabVC;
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

+ (void)applyVisibilityIn:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 4) return;
    NSString *name = THSXNameOf(view);
    if ([name containsString:@"TabBarItemView"] || [name containsString:@"CustomTabBarItemView"]) {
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
    UIWindow *key = THSXKeyWindow();
    if (!key) return;
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
    if (!tabVC) return;
    UIView *bar = [self tabBarViewOf:tabVC];
    if (!bar) return;
    [self applyVisibilityIn:bar depth:0];
}

#pragma mark - 底栏外观（透明 / 全隐藏）

+ (NSString *)tabBarMode {
    NSString *path = [THSXConfigDir() stringByAppendingPathComponent:@"tabbar.txt"];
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

/// 把格子的图标/文字藏起来，但格子本身继续可点（UIControl 不动）
+ (void)setItemContentHidden:(BOOL)hidden inView:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 4) return;
    NSString *name = THSXNameOf(view);
    if ([name containsString:@"TabBarItemView"] || [name containsString:@"CustomTabBarItemView"]) {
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

+ (void)applyTabBarAppearance {
    NSString *mode = [self tabBarMode];
    if ([mode isEqualToString:@"normal"]) return;

    UIWindow *key = THSXKeyWindow();
    if (!key) return;
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
    if (!tabVC) return;
    UIView *bar = [self tabBarViewOf:tabVC];
    if (!bar) return;

    if (bar.backgroundColor && ![bar.backgroundColor isEqual:[UIColor clearColor]]) {
        bar.backgroundColor = [UIColor clearColor];
        THSXLog(@"TAB 底栏背景透明");
    }

    // 隐藏背景图/毛玻璃/分割线，但不动包含格子视图的容器
    for (UIView *sub in bar.subviews) {
        if ([sub isKindOfClass:[UIControl class]]) continue;
        if ([self containsTabItem:sub depth:0]) continue;
        if ([sub isKindOfClass:[UIImageView class]] || [sub isKindOfClass:[UIVisualEffectView class]]) {
            if (!sub.hidden) sub.hidden = YES;
        } else if (sub.bounds.size.height > 0 && sub.bounds.size.height < 3.0) {
            if (!sub.hidden) sub.hidden = YES;      // 顶部分割线
        } else {
            sub.backgroundColor = [UIColor clearColor];
        }
    }

    BOOL hideIcons = [mode isEqualToString:@"hidden"];
    [self setItemContentHidden:hideIcons inView:bar depth:0];
}

+ (NSInteger)indexOfTabContaining:(NSString *)text in:(NSArray<UIViewController *> *)vcs {    for (NSUInteger i = 0; i < vcs.count; i++) {
        UIViewController *vc = vcs[i];
        NSString *title = vc.tabBarItem.title ?: vc.title;
        if ([title isKindOfClass:[NSString class]] && [title containsString:text]) return (NSInteger)i;
    }
    return -1;
}

#pragma mark - 默认页

+ (void)applyDefaultTabIfNeeded {
    if (gDefaultTabApplied) return;
    if (gStartTime > 0 && [NSDate timeIntervalSinceReferenceDate] - gStartTime > 12.0) {
        gDefaultTabApplied = YES;
        return;
    }
    UIWindow *key = THSXKeyWindow();
    if (!key) return;
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
    if (![tabVC isKindOfClass:[UITabBarController class]]) return;

    UITabBarController *tc = (UITabBarController *)tabVC;
    NSArray<UIViewController *> *vcs = tc.viewControllers;
    if (vcs.count < 2) return;

    NSInteger idx = [self indexOfTabContaining:@"自选" in:vcs];
    if (idx < 0) return;
    if ((NSInteger)tc.selectedIndex == idx) {
        gDefaultTabApplied = YES;
        THSXLog(@"TAB 已在自选页（index=%ld）", (long)idx);
        return;
    }
    [tc setSelectedIndex:(NSUInteger)idx];
    THSXLog(@"TAB 默认切到自选页（index=%ld）", (long)idx);
}

+ (void)startDefaultTabWatching {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            gStartTime = [NSDate timeIntervalSinceReferenceDate];
            if (gTabTimer) return;
            gTabTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(gTabTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)),
                                      (uint64_t)(0.8 * NSEC_PER_SEC),
                                      (uint64_t)(0.1 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gTabTimer, ^{
                [self applyDefaultTabIfNeeded];
                [self applyTabBarItemVisibility];
                [self applyTabBarAppearance];
            });
            dispatch_resume(gTabTimer);
        });
    });
}

@end
