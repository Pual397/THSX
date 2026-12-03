//
//  THSXDiag.m
//

#import "THSXDiag.h"
#import <objc/runtime.h>
#import <objc/message.h>

#define THSX_EVENT_CAP 400
#define THSX_WINDOW_TAG 0x7B5D0001

static NSMutableArray<NSString *> *gEvents = nil;
static NSDateFormatter *gStampFmt = nil;
static NSDateFormatter *gClockFmt = nil;

#pragma mark - 小工具

static NSDateFormatter *THSXStampFormatter(void) {
    if (!gStampFmt) {
        gStampFmt = [[NSDateFormatter alloc] init];
        gStampFmt.dateFormat = @"yyyyMMdd-HHmmss";
        gStampFmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    }
    return gStampFmt;
}

static NSDateFormatter *THSXClockFormatter(void) {
    if (!gClockFmt) {
        gClockFmt = [[NSDateFormatter alloc] init];
        gClockFmt.dateFormat = @"HH:mm:ss.SSS";
        gClockFmt.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    }
    return gClockFmt;
}

static NSString *THSTruncate(NSString *s, NSUInteger max) {
    if (![s isKindOfClass:[NSString class]]) return @"";
    NSString *one = [s stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"];
    if (one.length <= max) return one;
    return [[one substringToIndex:max] stringByAppendingString:@"…"];
}

NSString *THSXDisplayName(NSString *rawClass) {
    if (![rawClass isKindOfClass:[NSString class]] || rawClass.length == 0) return @"?";
    if (![rawClass hasPrefix:@"_Tt"]) return rawClass;

    NSMutableString *out = [NSMutableString string];
    NSUInteger i = 3;  // 跳过 "_Tt"，后面是 C/U/V/P 之类的种类字母
    while (i < rawClass.length &&
           ![[NSCharacterSet decimalDigitCharacterSet] characterIsMember:[rawClass characterAtIndex:i]]) {
        i++;
    }
    while (i < rawClass.length) {
        unichar c = [rawClass characterAtIndex:i];
        if (![[NSCharacterSet decimalDigitCharacterSet] characterIsMember:c]) break;
        NSUInteger j = i;
        while (j < rawClass.length &&
               [[NSCharacterSet decimalDigitCharacterSet] characterIsMember:[rawClass characterAtIndex:j]]) {
            j++;
        }
        NSInteger len = [[rawClass substringWithRange:NSMakeRange(i, j - i)] integerValue];
        if (len <= 0 || j + (NSUInteger)len > rawClass.length) break;
        NSString *part = [rawClass substringWithRange:NSMakeRange(j, (NSUInteger)len)];
        if (out.length) [out appendString:@"."];
        [out appendString:part];
        i = j + (NSUInteger)len;
    }
    return out.length ? out : rawClass;
}

NSString *THSXNameOf(id obj) {
    if (!obj) return @"nil";
    return THSXDisplayName(NSStringFromClass([obj class]));
}

#pragma mark - 类型编码解码

static NSString *THSXDecodeOne(const char **pp) {
    const char *p = *pp;
    if (!p || !*p) { if (pp) *pp = p; return @"?"; }
    while (*p && ((*p >= '0' && *p <= '9') || strchr("rnNoORV", *p))) p++;
    if (!*p) { *pp = p; return @"?"; }

    NSString *res = @"?";
    switch (*p) {
        case 'v': res = @"void"; p++; break;
        case 'c': res = @"char"; p++; break;
        case 'C': res = @"unsigned char"; p++; break;
        case 'B': res = @"BOOL"; p++; break;
        case 'i': res = @"int"; p++; break;
        case 'I': res = @"unsigned int"; p++; break;
        case 's': res = @"short"; p++; break;
        case 'S': res = @"unsigned short"; p++; break;
        case 'l': res = @"long"; p++; break;
        case 'L': res = @"unsigned long"; p++; break;
        case 'q': res = @"long long"; p++; break;
        case 'Q': res = @"unsigned long long"; p++; break;
        case 'f': res = @"float"; p++; break;
        case 'd': res = @"double"; p++; break;
        case 'D': res = @"long double"; p++; break;
        case '*': res = @"char*"; p++; break;
        case '#': res = @"Class"; p++; break;
        case ':': res = @"SEL"; p++; break;
        case '?': res = @"void*"; p++; break;
        case '@': {
            p++;
            if (*p == '"') {
                p++;
                const char *s = p;
                while (*p && *p != '"') p++;
                NSString *cls = [[NSString alloc] initWithBytes:s length:(NSUInteger)(p - s) encoding:NSUTF8StringEncoding];
                if (*p) p++;
                res = [NSString stringWithFormat:@"%@ *", cls ?: @"id"];
            } else if (*p == '?') {
                p++;
                res = @"block";
            } else {
                res = @"id";
            }
            break;
        }
        case '^': {
            p++;
            NSString *inner = THSXDecodeOne(&p);
            res = [inner stringByAppendingString:@"*"];
            break;
        }
        case '{': {
            p++;
            const char *s = p;
            while (*p && *p != '=' && *p != '}') p++;
            res = [[NSString alloc] initWithBytes:s length:(NSUInteger)(p - s) encoding:NSUTF8StringEncoding] ?: @"struct";
            while (*p && *p != '}') p++;
            if (*p == '}') p++;
            break;
        }
        case '[': {
            p++;
            while (*p && *p >= '0' && *p <= '9') p++;
            NSString *inner = THSXDecodeOne(&p);
            while (*p && *p != ']') p++;
            if (*p == ']') p++;
            res = [inner stringByAppendingString:@"[]"];
            break;
        }
        case '(': {
            p++;
            while (*p && *p != ')') p++;
            if (*p == ')') p++;
            res = @"union";
            break;
        }
        case 'b': {
            p++;
            while (*p && *p >= '0' && *p <= '9') p++;
            res = @"bitfield";
            break;
        }
        default:
            res = [NSString stringWithFormat:@"%c", *p];
            p++;
            break;
    }
    *pp = p;
    return res;
}

NSString *THSXMethodSignature(BOOL isClassMethod, const char *selName, const char *types) {
    NSString *sel = selName ? @(selName) : @"?";
    const char *p = types;
    NSString *ret = @"id";
    NSMutableArray<NSString *> *args = [NSMutableArray array];

    if (p && *p) {
        ret = THSXDecodeOne(&p);
        NSInteger guard = 0;
        while (p && *p && guard++ < 64) {
            const char *before = p;
            NSString *t = THSXDecodeOne(&p);
            if (!t.length || p == before) break;
            [args addObject:t];
        }
    }
    // 扔掉 self 和 _cmd
    if (args.count >= 2) [args removeObjectsInRange:NSMakeRange(0, 2)];

    NSMutableString *sig = [NSMutableString string];
    [sig appendFormat:@"%@ (%@)", isClassMethod ? @"+" : @"-", ret];

    if (![sel containsString:@":"]) {
        [sig appendString:sel];
        return sig;
    }
    NSArray<NSString *> *comps = [sel componentsSeparatedByString:@":"];
    NSUInteger idx = 0;
    for (NSUInteger i = 0; i + 1 < comps.count; i++) {
        NSString *part = comps[i];
        NSString *argType = idx < args.count ? args[idx] : @"?";
        idx++;
        if (i == 0 && part.length == 0) {
            [sig appendFormat:@"(%@)", argType];
        } else {
            [sig appendFormat:@"%@:(%@)", part, argType];
            if (i + 2 < comps.count) [sig appendString:@" "];
        }
    }
    return sig;
}

#pragma mark 行情 DSL 卡片清单

static void THSXCollectCards(UIView *view, NSMutableArray<UIView *> *out, NSInteger depth) {
    if (!view || depth > 40 || out.count > 60) return;
    if ([THSXNameOf(view) containsString:@"CardContainer"]) [out addObject:view];
    for (UIView *sub in view.subviews) THSXCollectCards(sub, out, depth + 1);
}

static void THSXCollectCardTexts(UIView *view, NSMutableArray<NSString *> *out, NSInteger depth, NSInteger limit) {
    if (!view || depth > 8 || out.count >= limit) return;
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)view).text;
        if (t.length && ![(NSArray *)out containsObject:t]) [out addObject:THSTruncate(t, 40)];
    }
    for (UIView *sub in view.subviews) THSXCollectCardTexts(sub, out, depth + 1, limit);
}

static NSString *THSXDumpIvars(id obj, NSInteger maxItems) {
    if (!obj) return @"(nil)";
    NSMutableString *sb = [NSMutableString string];
    unsigned int count = 0;
    Ivar *ivars = class_copyIvarList([obj class], &count);
    for (unsigned int i = 0; i < count && i < (unsigned int)maxItems; i++) {
        const char *name = ivar_getName(ivars[i]);
        if (!name) continue;
        NSString *key = [NSString stringWithUTF8String:name];
        id value = nil;
        @try { value = [obj valueForKey:key]; } @catch (NSException *e) { value = nil; }
        NSString *desc = @"nil";
        if ([value isKindOfClass:[NSString class]]) {
            desc = [NSString stringWithFormat:@"\"%@\"", THSTruncate(value, 120)];
        } else if ([value isKindOfClass:[NSArray class]]) {
            desc = [NSString stringWithFormat:@"NSArray(%lu)", (unsigned long)[(NSArray *)value count]];
        } else if ([value isKindOfClass:[NSDictionary class]]) {
            desc = [NSString stringWithFormat:@"NSDictionary(%lu)", (unsigned long)[(NSDictionary *)value count]];
        } else if (value) {
            desc = THSXNameOf(value);
        }
        [sb appendFormat:@"    %@ = %@\n", key, desc];
    }
    if (ivars) free(ivars);
    return sb;
}



#pragma mark - THSXDiag

@interface THSXDiag ()
+ (void)dumpScrollViews:(UIView *)view depth:(NSInteger)depth into:(NSMutableString *)sb;
+ (UIButton *)findButtonTitle:(NSString *)title in:(UIView *)root depth:(NSInteger)depth;
+ (NSString *)firstLabelTextIn:(UIView *)view depth:(NSInteger)depth;
@end

@implementation THSXDiag

+ (void)ensureStore {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gEvents = [NSMutableArray array];
    });
}

+ (void)event:(NSString *)fmt, ... {
    [self ensureStore];
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (!msg) return;

    NSString *line = [NSString stringWithFormat:@"%@ %@",
                      [THSXClockFormatter() stringFromDate:[NSDate date]], msg];
    @synchronized (gEvents) {
        [gEvents addObject:line];
        while (gEvents.count > THSX_EVENT_CAP) {
            [gEvents removeObjectAtIndex:0];
        }
    }
}

+ (NSString *)eventsText:(NSInteger)limit {
    [self ensureStore];
    NSArray<NSString *> *snapshot;
    @synchronized (gEvents) {
        snapshot = [gEvents copy];
    }
    NSInteger total = (NSInteger)snapshot.count;
    NSInteger from = 0;
    if (limit > 0 && total > limit) from = total - limit;

    NSMutableString *sb = [NSMutableString string];
    for (NSInteger i = from; i < total; i++) {
        [sb appendString:snapshot[(NSUInteger)i]];
        [sb appendString:@"\n"];
    }
    if (from > 0) {
        [sb appendFormat:@"…（更早 %ld 条已省略）\n", (long)from];
    }
    return sb;
}

+ (void)clearEvents {
    [self ensureStore];
    @synchronized (gEvents) {
        [gEvents removeAllObjects];
    }
}

+ (BOOL)isOwnWindow:(UIWindow *)w {
    // 0x7B5D0001 = 悬浮球/面板窗口，0x7B5D0003 = 工具浮窗
    return (w.tag & 0xFFFF0000) == 0x7B5D0000;
}

+ (NSArray<UIWindow *> *)appWindows {
    UIApplication *app = [UIApplication sharedApplication];
    NSMutableArray<UIWindow *> *out = [NSMutableArray array];
    for (UIWindow *w in app.windows) {
        if (![self isOwnWindow:w]) [out addObject:w];
    }
    [out sortUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        if (a.windowLevel == b.windowLevel) return NSOrderedSame;
        return a.windowLevel > b.windowLevel ? NSOrderedAscending : NSOrderedDescending;
    }];
    return out;
}

+ (UIWindow *)keyWindow {
    UIApplication *app = [UIApplication sharedApplication];
    NSMutableArray<UIWindow *> *candidates = [NSMutableArray array];
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in app.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            [candidates addObjectsFromArray:((UIWindowScene *)scene).windows];
        }
    }
    if (candidates.count == 0) [candidates addObjectsFromArray:app.windows];

    UIWindow *fallback = nil;
    for (UIWindow *w in candidates) {
        if ([self isOwnWindow:w] || w.hidden) continue;
        NSString *rootName = THSXNameOf(w.rootViewController).lowercaseString;
        // 键盘窗口 / 推送窗口 / 编辑浮层会抢走 isKeyWindow，跳过
        if ([rootName containsString:@"inputwindow"] ||
            [rootName containsString:@"texteffects"] ||
            [rootName containsString:@"editingoverlay"] ||
            [rootName containsString:@"pushwindow"]) continue;
        if (w.windowLevel == UIWindowLevelNormal) {
            if (w.isKeyWindow) return w;
            if (!fallback) fallback = w;
        }
    }
    if (fallback) return fallback;
    for (UIWindow *w in candidates) {
        if ([self isOwnWindow:w] || w.hidden) continue;
        return w;
    }
    return nil;
}

#pragma mark VC 收集

+ (void)collectViewControllers:(UIViewController *)vc
                        into:(NSMutableArray<UIViewController *> *)out
                       depth:(NSInteger)depth {
    if (!vc || depth > 12 || out.count > 200) return;
    [out addObject:vc];

    [self collectViewControllers:vc.presentedViewController into:out depth:depth + 1];
    if ([vc isKindOfClass:[UINavigationController class]]) {
        UINavigationController *nav = (UINavigationController *)vc;
        [self collectViewControllers:nav.visibleViewController into:out depth:depth + 1];
    }
    if ([vc isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tab = (UITabBarController *)vc;
        [self collectViewControllers:tab.selectedViewController into:out depth:depth + 1];
    }
    for (UIViewController *child in vc.childViewControllers) {
        [self collectViewControllers:child into:out depth:depth + 1];
    }
}

#pragma mark 视图信息

static BOOL THSXClassLooksLikeTab(NSString *cls) {
    NSString *low = cls.lowercaseString;
    if ([low containsString:@"tabbar"]) return YES;
    if ([low containsString:@"tabitem"]) return YES;
    if ([low containsString:@"bottommenu"]) return YES;
    if ([low containsString:@"bottombar"]) return YES;
    if ([low containsString:@"menubar"]) return YES;
    return NO;
}

static NSString *THSXViewExtras(UIView *v) {
    NSMutableString *ex = [NSMutableString string];

    NSString *ident = v.accessibilityIdentifier;
    if (ident.length) [ex appendFormat:@" id=\"%@\"", THSTruncate(ident, 60)];
    NSString *alabel = v.accessibilityLabel;
    if (alabel.length) [ex appendFormat:@" alab=\"%@\"", THSTruncate(alabel, 60)];

    if ([v respondsToSelector:@selector(text)]) {
        id t = ((id (*)(id, SEL))objc_msgSend)(v, @selector(text));
        if ([t isKindOfClass:[NSString class]] && [(NSString *)t length]) {
            [ex appendFormat:@" text=\"%@\"", THSTruncate(t, 70)];
        }
    }
    if ([v respondsToSelector:@selector(attributedText)]) {
        id t = ((id (*)(id, SEL))objc_msgSend)(v, @selector(attributedText));
        if ([t isKindOfClass:[NSAttributedString class]] && [(NSAttributedString *)t length]) {
            [ex appendFormat:@" atext=\"%@\"", THSTruncate([(NSAttributedString *)t string], 70)];
        }
    }
    if ([v respondsToSelector:@selector(currentTitle)]) {
        id t = ((id (*)(id, SEL))objc_msgSend)(v, @selector(currentTitle));
        if ([t isKindOfClass:[NSString class]] && [(NSString *)t length]) {
            [ex appendFormat:@" title=\"%@\"", THSTruncate(t, 60)];
        }
    }
    if ([v respondsToSelector:@selector(placeholder)]) {
        id t = ((id (*)(id, SEL))objc_msgSend)(v, @selector(placeholder));
        if ([t isKindOfClass:[NSString class]] && [(NSString *)t length]) {
            [ex appendFormat:@" ph=\"%@\"", THSTruncate(t, 60)];
        }
    }
    if ([v isKindOfClass:[UITableViewCell class]]) {
        UITableViewCell *cell = (UITableViewCell *)v;
        if (cell.textLabel.text.length) [ex appendFormat:@" cellText=\"%@\"", THSTruncate(cell.textLabel.text, 60)];
    }
    if ([v isKindOfClass:[UICollectionViewCell class]] || [v isKindOfClass:[UITableViewCell class]]) {
        NSIndexPath *ip = nil;
        if ([v isKindOfClass:[UICollectionViewCell class]]) {
            UICollectionView *cv = (UICollectionView *)[v superview];
            while (cv && ![cv isKindOfClass:[UICollectionView class]]) cv = (UICollectionView *)[cv superview];
            if ([cv isKindOfClass:[UICollectionView class]]) ip = [cv indexPathForCell:(UICollectionViewCell *)v];
        }
        if (ip) [ex appendFormat:@" idx=%ld-%ld", (long)ip.section, (long)ip.row];
    }
    if (v.userInteractionEnabled == NO) [ex appendString:@" noTouch"];
    return ex;
}

static void THSXDumpView(UIView *v, NSInteger depth, NSInteger maxDepth,
                         NSMutableString *sb, NSInteger *budget, NSInteger maxSiblings) {
    if (!v || *budget <= 0 || depth > maxDepth) return;
    (*budget)--;

    NSString *cls = THSXNameOf(v);
    NSMutableString *line = [NSMutableString string];
    for (NSInteger i = 0; i < depth; i++) [line appendString:@"  "];
    [line appendFormat:@"- %@ [%.1f,%.1f %.1fx%.1f] hidden=%d alpha=%.2f",
     cls, v.frame.origin.x, v.frame.origin.y, v.frame.size.width, v.frame.size.height,
     (int)v.hidden, v.alpha];
    if (v.tag) [line appendFormat:@" tag=%ld", (long)v.tag];
    [line appendString:THSXViewExtras(v)];
    [sb appendString:line];
    [sb appendString:@"\n"];

    NSArray<UIView *> *children = v.subviews;
    NSInteger n = (NSInteger)children.count;
    if (n == 0) return;
    if (maxSiblings > 0 && n > maxSiblings) {
        for (NSInteger i = 0; i < maxSiblings; i++) {
            THSXDumpView(children[(NSUInteger)i], depth + 1, maxDepth, sb, budget, maxSiblings);
        }
        for (NSInteger i = 0; i < depth; i++) [sb appendString:@"  "];
        [sb appendFormat:@"  …（还有 %ld 个子视图省略）\n", (long)(n - maxSiblings)];
        return;
    }
    for (UIView *c in children) {
        THSXDumpView(c, depth + 1, maxDepth, sb, budget, maxSiblings);
    }
}

static void THSXCollectTexts(UIView *v, NSInteger depth, NSMutableArray<NSString *> *out) {
    if (!v || depth > 8 || out.count > 40) return;
    if ([v respondsToSelector:@selector(text)]) {
        id t = ((id (*)(id, SEL))objc_msgSend)(v, @selector(text));
        if ([t isKindOfClass:[NSString class]] && [(NSString *)t length]) {
            NSString *s = THSTruncate(t, 24);
            if (![out containsObject:s]) [out addObject:s];
        }
    }
    if ([v respondsToSelector:@selector(currentTitle)]) {
        id t = ((id (*)(id, SEL))objc_msgSend)(v, @selector(currentTitle));
        if ([t isKindOfClass:[NSString class]] && [(NSString *)t length]) {
            NSString *s = THSTruncate(t, 24);
            if (![out containsObject:s]) [out addObject:s];
        }
    }
    for (UIView *c in v.subviews) THSXCollectTexts(c, depth + 1, out);
}

static void THSXFindTabLikeViews(UIView *v, NSMutableArray<UIView *> *out, NSInteger depth) {
    if (!v || depth > 30 || out.count > 40) return;
    if (THSXClassLooksLikeTab(THSXNameOf(v))) [out addObject:v];
    for (UIView *c in v.subviews) THSXFindTabLikeViews(c, out, depth + 1);
}

#pragma mark 快照

+ (NSString *)snapshotScope:(THSXScope)scope {
    NSMutableString *sb = [NSMutableString string];
    NSBundle *bundle = [NSBundle mainBundle];
    NSDictionary *info = bundle.infoDictionary;
    UIScreen *screen = [UIScreen mainScreen];
    CGRect bounds = screen.bounds;

    [sb appendFormat:@"=== THSX diag v%@ ===\n", THSX_VERSION];
    [sb appendFormat:@"time=%s\n", [[[NSDate date] description] UTF8String]];
    [sb appendFormat:@"app=%@ %@ (%@)\n",
     info[@"CFBundleIdentifier"] ?: @"?",
     info[@"CFBundleShortVersionString"] ?: @"?",
     info[@"CFBundleVersion"] ?: @"?"];
    [sb appendFormat:@"device=%@ iOS %@ screen=%.0fx%.0f scale=%.1f\n",
     [UIDevice currentDevice].model,
     [UIDevice currentDevice].systemVersion,
     bounds.size.width, bounds.size.height, screen.scale];
    [sb appendFormat:@"process 运行 %.0f 秒, 线程=%@\n",
     [NSProcessInfo processInfo].systemUptime,
     [NSThread isMainThread] ? @"main" : @"other"];
    [sb appendString:@"hooks: UIViewController / UITabBarController / UITabBar / UINavigationController / UIWindow\n\n"];

    // 窗口
    NSArray<UIWindow *> *wins = [self appWindows];
    [sb appendFormat:@"--- 窗口 (%lu) ---\n", (unsigned long)wins.count];
    for (UIWindow *w in wins) {
        [sb appendFormat:@"window %@ level=%.1f hidden=%d frame=[%.0f,%.0f %.0fx%.0f] rootVC=%@ subviews=%lu\n",
         THSXNameOf(w), w.windowLevel, (int)w.hidden,
         w.frame.origin.x, w.frame.origin.y, w.frame.size.width, w.frame.size.height,
         THSXNameOf(w.rootViewController), (unsigned long)w.subviews.count];
    }
    [sb appendString:@"\n"];

    // VC 链
    UIWindow *key = [self keyWindow];
    [sb appendFormat:@"--- VC 链 (keyWindow=%@) ---\n", THSXNameOf(key)];
    NSMutableArray<UIViewController *> *vcs = [NSMutableArray array];
    [self collectViewControllers:key.rootViewController into:vcs depth:0];
    for (UIViewController *vc in vcs) {
        NSMutableString *line = [NSMutableString string];
        [line appendFormat:@"- %@", THSXNameOf(vc)];
        if ([vc isKindOfClass:[UITabBarController class]]) {
            UITabBarController *tc = (UITabBarController *)vc;
            [line appendFormat:@" [UITabBarController selected=%ld vcs=%lu]",
             (long)tc.selectedIndex, (unsigned long)tc.viewControllers.count];
        }
        if ([vc isKindOfClass:[UINavigationController class]]) {
            UINavigationController *nav = (UINavigationController *)vc;
            [line appendFormat:@" [UINavigationController vcs=%lu]", (unsigned long)nav.viewControllers.count];
        }
        NSString *title = vc.title;
        if (title.length) [line appendFormat:@" title=\"%@\"", THSTruncate(title, 40)];
        [sb appendFormat:@"%@%s\n", line, vc.isViewLoaded ? "" : " (view 未加载)"];
    }
    [sb appendString:@"\n"];

    // 底栏
    [sb appendString:@"--- 底栏相关 ---\n"];
    NSInteger tabItemCount = 0;
    for (UIViewController *vc in vcs) {
        if (![vc isKindOfClass:[UITabBarController class]]) continue;
        UITabBarController *tc = (UITabBarController *)vc;
        [sb appendFormat:@"[UITabBarController] %@ selectedIndex=%ld\n", THSXNameOf(tc), (long)tc.selectedIndex];
        NSArray<UIViewController *> *list = tc.viewControllers;
        for (NSUInteger i = 0; i < list.count; i++) {
            UIViewController *c = list[i];
            NSString *t = c.title;
            if (!t.length && [c isKindOfClass:[UINavigationController class]]) {
                t = ((UINavigationController *)c).topViewController.title;
            }
            [sb appendFormat:@"  vc[%lu] %@ title=\"%@\" tabBarItem.title=\"%@\" tag=%ld enabled=%d\n",
             (unsigned long)i, THSXNameOf(c), THSTruncate(t ?: @"", 40),
             THSTruncate(c.tabBarItem.title ?: @"", 40), (long)c.tabBarItem.tag,
             (int)c.tabBarItem.isEnabled];
            tabItemCount++;
        }
        UITabBar *bar = tc.tabBar;
        if (bar) {
            [sb appendFormat:@"  UITabBar %@ frame=[%.1f,%.1f %.1fx%.1f] hidden=%d items=%lu\n",
             THSXNameOf(bar), bar.frame.origin.x, bar.frame.origin.y,
             bar.frame.size.width, bar.frame.size.height,
             (int)bar.hidden, (unsigned long)bar.items.count];
            for (UITabBarItem *it in bar.items) {
                [sb appendFormat:@"    item title=\"%@\" tag=%ld enabled=%d\n",
                 THSTruncate(it.title ?: @"", 40), (long)it.tag, (int)it.isEnabled];
            }
        }
    }
    if (tabItemCount == 0) [sb appendString:@"（没找到 UITabBarController）\n"];

    // 自定义底栏视图
    NSMutableArray<UIView *> *tabLike = [NSMutableArray array];
    for (UIWindow *w in wins) THSXFindTabLikeViews(w, tabLike, 0);
    if (tabLike.count) {
        [sb appendFormat:@"\n--- 类名像底栏的视图 (%lu) ---\n", (unsigned long)tabLike.count];
        NSInteger budget = 900;
        for (UIView *v in tabLike) {
            NSMutableArray<NSString *> *texts = [NSMutableArray array];
            THSXCollectTexts(v, 0, texts);
            NSMutableString *chain = [NSMutableString string];
            UIView *p = v.superview;
            NSInteger lvl = 0;
            while (p && lvl < 6) {
                [chain appendFormat:@"%@ < ", THSXNameOf(p)];
                p = p.superview;
                lvl++;
            }
            [sb appendFormat:@"\n[底栏视图] %@ frame=[%.1f,%.1f %.1fx%.1f] hidden=%d alpha=%.2f superview链=%@ texts=(%@)\n",
             THSXNameOf(v), v.frame.origin.x, v.frame.origin.y, v.frame.size.width, v.frame.size.height,
             (int)v.hidden, v.alpha, chain, [texts componentsJoinedByString:@" | "]];
            THSXDumpView(v, 1, 8, sb, &budget, 40);
        }
    }
    [sb appendString:@"\n"];

    if (scope == THSXScopeTabBar) {
        [sb appendString:@"--- 事件流（新→旧，最近 60 条）---\n"];
        [sb appendString:[self eventsText:60]];
        return sb;
    }

    // 行情/DSL 卡片清单（放在视图层级之前，避免被 1800 行预算截断）
    [sb appendString:[self dslCardsText]];
    [sb appendString:@"\n"];

    // 布局/主题专项（页面高度、滚动 inset、底栏格子）
    [sb appendString:[self layoutReport]];
    [sb appendString:@"\n"];

    // 全量视图层级
    [sb appendString:@"--- 视图层级（每层最多 60 个子视图，最多 1800 行）---\n"];
    NSInteger budget = 1800;
    for (UIWindow *w in wins) {
        [sb appendFormat:@"\n[window %@ level=%.1f]\n", THSXNameOf(w), w.windowLevel];
        for (UIView *v in w.subviews) {
            THSXDumpView(v, 0, 26, sb, &budget, 60);
            if (budget <= 0) {
                [sb appendString:@"…（层级预算用完，已截断；可先点「只抓底栏」）\n"];
                break;
            }
        }
    }

    [sb appendString:@"\n--- 事件流（新→旧，最近 120 条）---\n"];
    [sb appendString:[self eventsText:120]];
    return sb;
}

#pragma mark 类结构

+ (NSString *)classDumpForKeyword:(NSString *)keyword maxClasses:(NSInteger)max {
    int total = objc_getClassList(NULL, 0);
    if (total <= 0) return @"objc_getClassList 失败\n";
    Class *classes = (__unsafe_unretained Class *)malloc(sizeof(Class) * (size_t)total);
    total = objc_getClassList(classes, total);

    NSString *kw = [keyword stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *kwLow = kw.lowercaseString;

    NSMutableArray<NSString *> *matched = [NSMutableArray array];
    for (int i = 0; i < total; i++) {
        NSString *name = @(class_getName(classes[i]));
        if (kw.length == 0 || [name.lowercaseString containsString:kwLow]) {
            [matched addObject:name];
        }
    }

    NSMutableString *sb = [NSMutableString string];
    [sb appendFormat:@"=== 类结构 dump  关键字=\"%@\"  命中 %lu / 总类数 %d ===\n\n",
     kw, (unsigned long)matched.count, total];

    [matched sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        if (a.length == b.length) return [a compare:b];
        return a.length < b.length ? NSOrderedAscending : NSOrderedDescending;
    }];

    NSInteger limit = max > 0 ? max : 30;
    NSInteger shown = 0;
    for (NSString *name in matched) {
        if (shown >= limit) {
            [sb appendFormat:@"…（还有 %lu 个匹配类未展开，可换更精确的关键字）\n",
             (unsigned long)(matched.count - (NSUInteger)shown)];
            break;
        }
        shown++;

        Class cls = NSClassFromString(name);
        if (!cls) continue;

        NSMutableString *chain = [NSMutableString string];
        Class c = cls;
        NSInteger guard = 0;
        while (c && guard++ < 12) {
            if (chain.length) [chain appendString:@" -> "];
            [chain appendString:THSXDisplayName(@(class_getName(c)))];
            c = class_getSuperclass(c);
        }

        unsigned int imCount = 0, cmCount = 0, ivCount = 0, prCount = 0;
        Method *ims = class_copyMethodList(cls, &imCount);
        Method *cms = class_copyMethodList(object_getClass(cls), &cmCount);
        Ivar *ivs = class_copyIvarList(cls, &ivCount);
        Protocol *__unsafe_unretained *prs = class_copyProtocolList(cls, &prCount);

        [sb appendFormat:@"\n## %@ : %@\n", THSXDisplayName(name), chain];
        [sb appendFormat:@"   %@ / 实例方法 %u / 类方法 %u / ivar %u / 协议 %u\n",
         name, imCount, cmCount, ivCount, prCount];
        for (unsigned int i = 0; i < prCount; i++) {
            [sb appendFormat:@"   proto %s\n", protocol_getName(prs[i])];
        }

        for (unsigned int i = 0; i < imCount && i < 400; i++) {
            [sb appendFormat:@"   %@\n",
             THSXMethodSignature(NO, sel_getName(method_getName(ims[i])), method_getTypeEncoding(ims[i]))];
        }
        for (unsigned int i = 0; i < cmCount && i < 200; i++) {
            [sb appendFormat:@"   %@\n",
             THSXMethodSignature(YES, sel_getName(method_getName(cms[i])), method_getTypeEncoding(cms[i]))];
        }
        for (unsigned int i = 0; i < ivCount; i++) {
            [sb appendFormat:@"   ivar %s : %s\n", ivar_getName(ivs[i]), ivar_getTypeEncoding(ivs[i])];
        }
        if (imCount == 0 && cmCount == 0) {
            [sb appendString:@"   （没有 ObjC 方法：纯 Swift 类，或只有 @objc 属性）\n"];
        }

        if (ims) free(ims);
        if (cms) free(cms);
        if (ivs) free(ivs);
        if (prs) free((void *)prs);
    }

    if (classes) free(classes);
    return sb;
}

+ (NSString *)dslCardsText {
    NSMutableString *sb = [NSMutableString string];
    UIWindow *key = [self keyWindow];
    if (!key) return @"（没有 keyWindow）\n";

    // 1) 卡片清单：每个 CardContainer 的位置/高度/文本
    NSMutableArray<UIView *> *cards = [NSMutableArray array];
    THSXCollectCards(key, cards, 0);
    [sb appendFormat:@"--- DSL 卡片清单（%lu 个）---\n", (unsigned long)cards.count];
    for (NSUInteger i = 0; i < cards.count; i++) {
        UIView *card = cards[i];
        [sb appendFormat:@"[%lu] %@ frame=[%.0f,%.0f %.0fx%.0f] hidden=%d\n",
         (unsigned long)i, THSXNameOf(card),
         card.frame.origin.x, card.frame.origin.y,
         card.frame.size.width, card.frame.size.height, (int)card.hidden];
        NSMutableArray<NSString *> *texts = [NSMutableArray array];
        THSXCollectCardTexts(card, texts, 0, 8);
        if (texts.count) {
            [sb appendFormat:@"      文本=%@\n", [texts componentsJoinedByString:@" | "]];
        }
        NSMutableArray<NSString *> *kids = [NSMutableArray array];
        for (UIView *sub in card.subviews) [kids addObject:THSXNameOf(sub)];
        if (kids.count) [sb appendFormat:@"      子视图=%@\n", [kids componentsJoinedByString:@", "]];
    }

    // 2) DSL 页面 VC 的数据对象
    NSMutableArray<UIViewController *> *vcs = [NSMutableArray array];
    [self collectViewControllers:key.rootViewController into:vcs depth:0];
    for (UIViewController *vc in vcs) {
        NSString *name = THSXNameOf(vc);
        if (![name containsString:@"DSLViewController"] && ![name containsString:@"DSLPage"]) continue;
        [sb appendFormat:@"\n--- DSL 页面 VC: %@ ---\n", name];
        id page = nil;
        @try { page = [vc valueForKey:@"dslPage"]; } @catch (NSException *e) {}
        [sb appendFormat:@"  dslPage = %@\n", page ? THSXNameOf(page) : @"nil"];
        if (page) {
            id vm = nil;
            @try { vm = [page valueForKey:@"viewModel"]; } @catch (NSException *e) {}
            [sb appendFormat:@"  viewModel = %@\n", vm ? THSXNameOf(vm) : @"nil"];
            if (vm) [sb appendString:THSXDumpIvars(vm, 20)];
        }
        break;
    }
    return sb;
}

+ (NSString *)layoutReport {
    NSMutableString *sb = [NSMutableString string];
    UIWindow *key = [self keyWindow];
    if (!key) return @"（没有 keyWindow）\n";

    // 找 tab 控制器
    UIViewController *tabVC = nil;
    NSMutableArray<UIViewController *> *stack = [NSMutableArray arrayWithObject:key.rootViewController];
    NSInteger guard = 0;
    while (stack.count && guard++ < 200) {
        UIViewController *vc = stack.lastObject;
        [stack removeLastObject];
        if (!vc) continue;
        if ([vc isKindOfClass:[UITabBarController class]]) { tabVC = vc; break; }
        if (vc.presentedViewController) [stack addObject:vc.presentedViewController];
        if ([vc isKindOfClass:[UINavigationController class]]) {
            UIViewController *t = ((UINavigationController *)vc).topViewController;
            if (t) [stack addObject:t];
        }
        for (UIViewController *c in vc.childViewControllers) [stack addObject:c];
    }

    // 主题探针
    [sb appendString:@"\n=== 布局/主题专项 ===\n"];
    UIViewController *selected = nil;
    if ([tabVC isKindOfClass:[UITabBarController class]]) {
        selected = ((UITabBarController *)tabVC).selectedViewController;
    }
    CGFloat brightness = -1;
    UIColor *probe = nil;
    if (selected.isViewLoaded && selected.view.backgroundColor) {
        probe = selected.view.backgroundColor;
    } else if (key.backgroundColor) {
        probe = key.backgroundColor;
    }
    if (probe) {
        CGFloat r = 0, g = 0, b = 0, a = 0, w = 0;
        if ([probe getRed:&r green:&g blue:&b alpha:&a]) {
            brightness = 0.299 * r + 0.587 * g + 0.114 * b;
            [sb appendFormat:@"主题探针: 颜色 rgba(%.2f,%.2f,%.2f,%.2f) 亮度=%.2f -> 判定=%@\n",
             r, g, b, a, brightness, brightness < 0.5 ? @"夜间" : @"日间"];
        } else if ([probe getWhite:&w alpha:&a]) {
            brightness = w;
            [sb appendFormat:@"主题探针: 白灰 %.2f 亮度=%.2f -> 判定=%@\n",
             w, brightness, brightness < 0.5 ? @"夜间" : @"日间"];
        }
    }
    if (brightness < 0) [sb appendString:@"主题探针: 取不到颜色（会默认夜间）\n"];

    // 底栏视图
    UIView *bar = nil;
    if (tabVC && [tabVC respondsToSelector:NSSelectorFromString(@"tabView")]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        bar = fn(tabVC, NSSelectorFromString(@"tabView"));
    }
    if (![bar isKindOfClass:[UIView class]]) bar = nil;
    [sb appendFormat:@"底栏视图: %@ frame=[%.0f,%.0f %.0fx%.0f] hidden=%d alpha=%.2f bg=%@\n",
     THSXNameOf(bar), bar.frame.origin.x, bar.frame.origin.y, bar.frame.size.width, bar.frame.size.height,
     (int)bar.hidden, bar.alpha, bar.backgroundColor];
    NSInteger bi = 0;
    for (UIView *sub in bar.subviews) {
        [sb appendFormat:@"  底栏子视图[%ld] %@ [%.0f,%.0f %.0fx%.0f] hidden=%d bg=%@\n",
         (long)bi++, THSXNameOf(sub), sub.frame.origin.x, sub.frame.origin.y,
         sub.frame.size.width, sub.frame.size.height, (int)sub.hidden, sub.backgroundColor];
        NSInteger ci = 0;
        for (UIView *c in sub.subviews) {
            if (ci++ > 6) break;
            [sb appendFormat:@"      格子[%ld] %@ [%.0f,%.0f %.0fx%.0f] hidden=%d\n",
             (long)ci, THSXNameOf(c), c.frame.origin.x, c.frame.origin.y,
             c.frame.size.width, c.frame.size.height, (int)c.hidden];
        }
    }

    // 选中页高度 + 滚动视图 inset
    if (selected) {
        [sb appendFormat:@"选中页: %@ view=[%.0f,%.0f %.0fx%.0f] safeArea=%.0f/%.0f\n",
         THSXNameOf(selected), selected.view.frame.origin.x, selected.view.frame.origin.y,
         selected.view.frame.size.width, selected.view.frame.size.height,
         selected.view.safeAreaInsets.top, selected.view.safeAreaInsets.bottom];
        [self dumpScrollViews:selected.view depth:0 into:sb];
    }

    // 股票详情页底栏
    UIButton *order = [self findButtonTitle:@"下单" in:key depth:0];
    if (order) {
        UIView *cell = order.superview;
        UIView *row = cell.superview;
        [sb appendFormat:@"详情页底栏行: %@ [%.0f,%.0f %.0fx%.0f] 子视图=%lu\n",
         THSXNameOf(row), row.frame.origin.x, row.frame.origin.y,
         row.frame.size.width, row.frame.size.height, (unsigned long)row.subviews.count];
        NSInteger i = 0;
        for (UIView *c in row.subviews) {
            NSString *title = [self firstLabelTextIn:c depth:0];
            [sb appendFormat:@"  格子[%ld] %@ [%.0f,%.0f %.0fx%.0f] hidden=%d 标题=%@\n",
             (long)i++, THSXNameOf(c), c.frame.origin.x, c.frame.origin.y,
             c.frame.size.width, c.frame.size.height, (int)c.hidden, title ?: @"-"];
        }
    }

    return sb;
}

+ (void)dumpScrollViews:(UIView *)view depth:(NSInteger)depth into:(NSMutableString *)sb {
    if (!view || depth > 6) return;
    if ([view isKindOfClass:[UIScrollView class]]) {
        UIScrollView *sv = (UIScrollView *)view;
        [sb appendFormat:@"  滚动视图 %@ [%.0f,%.0f %.0fx%.0f] contentSize=%.0fx%.0f inset(t%.0f b%.0f) adjusted(b%.0f)\n",
         THSXNameOf(sv), sv.frame.origin.x, sv.frame.origin.y, sv.frame.size.width, sv.frame.size.height,
         sv.contentSize.width, sv.contentSize.height,
         sv.contentInset.top, sv.contentInset.bottom, sv.adjustedContentInset.bottom];
    }
    for (UIView *sub in view.subviews) [self dumpScrollViews:sub depth:depth + 1 into:sb];
}

+ (UIButton *)findButtonTitle:(NSString *)title in:(UIView *)root depth:(NSInteger)depth {
    if (!root || depth > 26) return nil;
    if ([root isKindOfClass:[UIButton class]]) {
        NSString *t = ((UIButton *)root).titleLabel.text;
        if ([t isEqualToString:title]) return (UIButton *)root;
    }
    for (UIView *sub in root.subviews) {
        UIButton *r = [self findButtonTitle:title in:sub depth:depth + 1];
        if (r) return r;
    }
    return nil;
}

+ (NSString *)firstLabelTextIn:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 6) return nil;
    if (view.hidden || view.alpha < 0.1) return nil;
    if ([view isKindOfClass:[UILabel class]] && ((UILabel *)view).text.length) return ((UILabel *)view).text;
    for (UIView *sub in view.subviews) {
        NSString *t = [self firstLabelTextIn:sub depth:depth + 1];
        if (t.length) return t;
    }
    return nil;
}

#pragma mark 底栏专项

static BOOL THSXBoolMsg(id obj, NSString *selName) {
    SEL s = NSSelectorFromString(selName);
    if (!obj || ![obj respondsToSelector:s]) return NO;
    BOOL (*fn)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
    return fn(obj, s);
}

static id THSXObjMsg(id obj, NSString *selName) {
    SEL s = NSSelectorFromString(selName);
    if (!obj || ![obj respondsToSelector:s]) return nil;
    id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return fn(obj, s);
}

static long THSXLongMsg(id obj, NSString *selName) {
    SEL s = NSSelectorFromString(selName);
    if (!obj || ![obj respondsToSelector:s]) return 0;
    long (*fn)(id, SEL) = (long (*)(id, SEL))objc_msgSend;
    return fn(obj, s);
}

+ (NSString *)tabBarReport {
    NSMutableString *sb = [NSMutableString string];
    [sb appendFormat:@"=== 底栏专项 v%@ ===\n", THSX_VERSION];
    [sb appendFormat:@"app=%@\n", [NSBundle mainBundle].bundleIdentifier ?: @"?"];

    NSMutableArray<UIViewController *> *vcs = [NSMutableArray array];
    for (UIWindow *w in [self appWindows]) {
        [self collectViewControllers:w.rootViewController into:vcs depth:0];
    }

    Class exClass = NSClassFromString(@"TabBarControllerEx");
    NSMutableArray *controllers = [NSMutableArray array];
    for (UIViewController *vc in vcs) {
        if (exClass && [vc isKindOfClass:exClass]) {
            if (![controllers containsObject:vc]) [controllers addObject:vc];
        } else if ([vc isKindOfClass:[UITabBarController class]]) {
            if (![controllers containsObject:vc]) [controllers addObject:vc];
        }
    }

    [sb appendFormat:@"视图里发现的 tab controller：%lu（TabBarControllerEx 存在=%d）\n\n",
     (unsigned long)controllers.count, exClass != nil];

    if (controllers.count == 0) {
        [sb appendString:@"没找到 tab controller。当前 VC 链：\n"];
        for (UIViewController *vc in vcs) {
            [sb appendFormat:@"- %@\n", THSXNameOf(vc)];
        }
        return sb;
    }

    NSMutableArray<NSString *> *tabTitles = [NSMutableArray array];
    for (id tc in controllers) {
        [sb appendFormat:@"## %@\n", THSXNameOf(tc)];
        [sb appendFormat:@"   hx_customTabBarActive = %d\n", THSXBoolMsg(tc, @"hx_customTabBarActive")];
        [sb appendFormat:@"   tabBarShowMode = %ld\n", THSXLongMsg(tc, @"tabBarShowMode")];

        NSArray *list = [tc viewControllers];
        [sb appendFormat:@"   viewControllers = %lu\n", (unsigned long)list.count];
        for (NSUInteger i = 0; i < list.count; i++) {
            UIViewController *c = list[i];
            UITabBarItem *item = c.tabBarItem;
            NSString *title = nil;
            if ([c isKindOfClass:[UINavigationController class]]) {
                title = ((UINavigationController *)c).topViewController.title;
            }
            [sb appendFormat:@"     [%lu] %@  vc.title=\"%@\"  item=%@ title=\"%@\" tag=%ld enabled=%d\n",
             (unsigned long)i, THSXNameOf(c),
             THSTruncate(c.title ?: @"", 30),
             THSXNameOf(item),
             THSTruncate(item.title ?: @"", 30),
             (long)item.tag, (int)item.isEnabled];
            if (title.length) [sb appendFormat:@"          nav.top.title=\"%@\"\n", THSTruncate(title, 30)];
            NSString *tt = item.title ?: title;
            if (tt.length) [tabTitles addObject:tt];
        }

        NSArray *items = [tc respondsToSelector:NSSelectorFromString(@"getItems")]
            ? THSXObjMsg(tc, @"getItems") : nil;
        if (items) {
            [sb appendFormat:@"   getItems = %lu\n", (unsigned long)items.count];
            for (NSUInteger i = 0; i < items.count; i++) {
                id it = items[i];
                NSString *t = [it isKindOfClass:[UITabBarItem class]] ? ((UITabBarItem *)it).title : @"";
                [sb appendFormat:@"     item[%lu] %@ title=\"%@\"\n",
                 (unsigned long)i, THSXNameOf(it), THSTruncate(t ?: @"", 30)];
            }
        } else {
            [sb appendString:@"   getItems：不可用\n"];
        }

        NSArray *biz = THSXObjMsg(tc, @"hxBusinessTabs");
        if (biz) {
            [sb appendFormat:@"   hxBusinessTabs = %lu\n", (unsigned long)biz.count];
            for (NSUInteger i = 0; i < biz.count && i < 20; i++) {
                [sb appendFormat:@"     biz[%lu] %@\n", (unsigned long)i, THSXNameOf(biz[i])];
            }
        }

        UIView *tabView = THSXObjMsg(tc, @"tabView");
        UIView *customBar = THSXObjMsg(tc, @"hxCustomTabBar");
        [sb appendFormat:@"   _tabView = %@  frame=[%.1f,%.1f %.1fx%.1f]  subviews=%lu\n",
         THSXNameOf(tabView), tabView.frame.origin.x, tabView.frame.origin.y,
         tabView.frame.size.width, tabView.frame.size.height, (unsigned long)tabView.subviews.count];
        [sb appendFormat:@"   _hxCustomTabBar = %@  frame=[%.1f,%.1f %.1fx%.1f]  subviews=%lu\n",
         THSXNameOf(customBar), customBar.frame.origin.x, customBar.frame.origin.y,
         customBar.frame.size.width, customBar.frame.size.height, (unsigned long)customBar.subviews.count];

        UITabBar *bar = [tc tabBar];
        [sb appendFormat:@"   UITabBar=%@ frame=[%.1f,%.1f %.1fx%.1f] hidden=%d items=%lu\n",
         THSXNameOf(bar), bar.frame.origin.x, bar.frame.origin.y,
         bar.frame.size.width, bar.frame.size.height, (int)bar.hidden,
         (unsigned long)bar.items.count];

        NSInteger budget = 600;
        if (tabView) {
            [sb appendString:@"\n   --- _tabView 子树 ---\n"];
            THSXDumpView(tabView, 1, 6, sb, &budget, 40);
        }
        if (customBar) {
            [sb appendString:@"\n   --- _hxCustomTabBar 子树 ---\n"];
            THSXDumpView(customBar, 1, 6, sb, &budget, 40);
        }
        [sb appendString:@"\n"];
    }

    // 生成 keep-tabs.txt 模板（全部注释，避免误裁；存在则不覆盖）
    NSString *keepPath = [[self documentsDir] stringByAppendingPathComponent:@"keep-tabs.txt"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:keepPath] && tabTitles.count) {
        NSMutableString *tpl = [NSMutableString string];
        [tpl appendString:@"# 底栏要保留的标题，每行一个；# 开头是注释。改完重启 App 生效。\n"];
        [tpl appendString:@"# 全部注释 / 删除本文件 = 使用内置白名单：首页 行情 自选 交易\n"];
        [tpl appendString:@"# 下面是当前抓到的底栏标题（要保留某个，就把该行行首的 # 去掉）：\n"];
        for (NSString *t in tabTitles) {
            [tpl appendFormat:@"# %@\n", t];
        }
        [tpl writeToFile:keepPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [sb appendFormat:@"\n（已生成底栏标题模板：%@）\n", keepPath];
    }

    [sb appendString:@"--- 最近事件 ---\n"];
    [sb appendString:[self eventsText:80]];
    return sb;
}

#pragma mark 落盘

+ (NSString *)documentsDir {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    NSString *dir = [doc stringByAppendingPathComponent:@"THSX"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return dir;
}

+ (NSString *)saveAndCopy:(NSString *)text name:(NSString *)name {
    if (text.length == 0) return @"";
    NSString *stamp = [THSXStampFormatter() stringFromDate:[NSDate date]];
    NSString *safeName = name.length ? name : @"diag";
    NSString *path = [[self documentsDir] stringByAppendingPathComponent:
                      [NSString stringWithFormat:@"%@-%@.txt", safeName, stamp]];
    NSError *err = nil;
    BOOL ok = [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err];
    [UIPasteboard generalPasteboard].string = text;
    NSLog(@"[THSX] saved %@ ok=%d bytes=%lu err=%@", path, ok, (unsigned long)text.length, err);
    return ok ? path : [NSString stringWithFormat:@"写入失败: %@", err.localizedDescription];
}

@end
