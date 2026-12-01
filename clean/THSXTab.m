//
//  THSXTab.m
//

#import "THSXTab.h"
#import "THSXCore.h"

static dispatch_source_t gTabTimer = nil;
static BOOL gDefaultTabApplied = NO;
static NSTimeInterval gStartTime = 0;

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

static NSString *THSXTabTitleOf(UIViewController *vc) {
    NSString *t = vc.tabBarItem.title;
    if (!t.length) t = vc.title;
    if (!t.length && [vc isKindOfClass:[UINavigationController class]]) {
        t = ((UINavigationController *)vc).topViewController.title;
    }
    return t ?: @"";
}

#pragma mark - 裁剪

+ (NSArray *)filterViewControllers:(NSArray *)vcs tag:(NSString *)tag {
    if (![vcs isKindOfClass:[NSArray class]] || vcs.count == 0) return vcs;
    NSArray<NSString *> *keep = [self keepTitles];

    NSMutableArray *kept = [NSMutableArray array];
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (id obj in vcs) {
        if (![obj isKindOfClass:[UIViewController class]]) {
            [kept addObject:obj];
            continue;
        }
        NSString *title = THSXTabTitleOf(obj);
        [titles addObject:[NSString stringWithFormat:@"%@(%@)", THSXNameOf(obj), title]];
        if (THSXTitleMatches(title, keep)) [kept addObject:obj];
    }

    if (kept.count < 2 || kept.count >= vcs.count) {
        THSXLog(@"TAB 裁剪跳过[%@]：原 %lu 个 [%@]，命中 %lu，白名单=%@",
                tag, (unsigned long)vcs.count, [titles componentsJoinedByString:@", "],
                (unsigned long)kept.count, [keep componentsJoinedByString:@"/"]);
        return vcs;
    }

    THSXLog(@"TAB 裁剪[%@]：%lu -> %lu，白名单=%@，原=[%@]",
            tag, (unsigned long)vcs.count, (unsigned long)kept.count,
            [keep componentsJoinedByString:@"/"], [titles componentsJoinedByString:@", "]);
    return [kept copy];
}

+ (NSArray *)filterItems:(NSArray *)items tag:(NSString *)tag {
    if (![items isKindOfClass:[NSArray class]] || items.count == 0) return items;
    NSArray<NSString *> *keep = [self keepTitles];

    NSMutableArray *kept = [NSMutableArray array];
    for (id obj in items) {
        NSString *title = [obj isKindOfClass:[UITabBarItem class]] ? ((UITabBarItem *)obj).title : @"";
        if (THSXTitleMatches(title ?: @"", keep)) [kept addObject:obj];
    }
    if (kept.count < 2 || kept.count >= items.count) return items;
    THSXLog(@"TAB 裁 item[%@]：%lu -> %lu", tag,
            (unsigned long)items.count, (unsigned long)kept.count);
    return [kept copy];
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

    for (NSUInteger i = 0; i < vcs.count; i++) {
        UIViewController *vc = vcs[i];
        NSString *title = vc.tabBarItem.title ?: vc.title;
        if (![title isKindOfClass:[NSString class]] || ![title containsString:@"自选"]) continue;

        if (tc.selectedIndex == i) {
            gDefaultTabApplied = YES;
            THSXLog(@"TAB 已在自选页（index=%lu）", (unsigned long)i);
            return;
        }
        [tc setSelectedIndex:i];
        THSXLog(@"TAB 默认切到自选页（index=%lu）", (unsigned long)i);
        return;
    }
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
                                      (uint64_t)(0.4 * NSEC_PER_SEC),
                                      (uint64_t)(0.1 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gTabTimer, ^{
                [self applyDefaultTabIfNeeded];
            });
            dispatch_resume(gTabTimer);
        });
    });
}

@end
