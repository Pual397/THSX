//
//  THSXHQ.m
//  行情页清理：去掉「收盘点评」卡片留下的那一整块区域
//
//  结论（1.12.0 实测，别再走弯路）：
//  · 「收盘点评 / 午评」卡是原生 DSL 组件 HXHQMarketEssentials.MarketEssentialsDSL，挂在 DSLRender.Flex 里。
//  · 卡的高度写在下发的 DSL 节点里：hook -sizeThatFits: 返回 0 无效，删 JSON 节点也无效
//    （App 的 header 高度与 H5 顶部占位各有一份来源，跟节点无关）。
//  · 真正决定「留白」的是两处：宿主 UITableViewCell 的高度、以及 H5 页顶 div#iosHead 的占位高度。
//    两者都等于 header 高度（364pt），而卡只画到 243pt。
//  → 所以唯一有效的做法：把这两处一起收到 243pt（最后一张卡的下边缘）。
//    原生侧在本文件（THSXHQCollapseHeader），H5 侧在 THSXWeb（#iosHead 高度）。
//
//  安全边界：不 hook App 的任何方法；只隐藏视图 + 调整 header 容器高度 + 改 H5 占位样式。
//  最坏结果是「没变化」。
//

#import "THSXHQ.h"
#import "THSXCore.h"
#import "THSXWeb.h"
#import "THSXTab.h"
#import <objc/runtime.h>

static dispatch_source_t gHQTimer = nil;
static NSMutableArray<NSString *> *gInstallNotes = nil;

static void THSXHQNote(NSString *s) {
    if (!gInstallNotes) gInstallNotes = [NSMutableArray array];
    if (s) [gInstallNotes addObject:s];
}

#pragma mark - 配置

static NSString *THSXHQConfigPath(void) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    NSString *dir = [doc stringByAppendingPathComponent:@"THSX"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return [dir stringByAppendingPathComponent:@"hq-clean.txt"];
}

static NSArray<NSString *> *gTokens = nil;
static NSTimeInterval gTokensAt = 0;

static void THSXHQResetTokenCache(void) {
    gTokens = nil;
    gTokensAt = 0;
}

@interface THSXHQ (Private)
+ (void)checkReportTrigger;
@end

@implementation THSXHQ

+ (NSArray<NSString *> *)cleanTokens {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (gTokens && now - gTokensAt < 2.0) return gTokens;

    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *path = THSXHQConfigPath();
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (content == nil) {
        // 没配过 -> 默认清理
        [out addObject:@"review"];
    } else {
        for (NSString *line in [content componentsSeparatedByString:@"\n"]) {
            NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            t = t.lowercaseString;
            if (!t.length || [t hasPrefix:@"#"]) continue;
            if ([t isEqualToString:@"off"] || [t isEqualToString:@"none"] || [t isEqualToString:@"0"]) continue;
            if (![out containsObject:t]) [out addObject:t];
        }
    }
    gTokens = [out copy];
    gTokensAt = now;
    return gTokens;
}

+ (BOOL)shouldClean:(NSString *)block {
    if (!block.length) return NO;
    return [[self cleanTokens] containsObject:block.lowercaseString];
}

+ (BOOL)anyCleanEnabled {
    return [self cleanTokens].count > 0;
}

+ (void)setCleanEnabled:(BOOL)on {
    NSString *text = on ? @"# 行情页要清理的块：review=收盘点评卡片\n# （功能宫格的开关在 h5-clean.txt 的 grid）\nreview\n"
                        : @"# 空 = 行情页保持原样\n";
    [text writeToFile:THSXHQConfigPath() atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    THSXHQResetTokenCache();
    THSXLog(@"HQ 清理开关 -> %@", on ? @"开" : @"关");
}

#pragma mark - 头部塌陷：把点评卡留下的 113pt 空白从原生 header 里切掉
//
// 现场证据（hq-scan-20261209-150645）：
//   H5 页面顶部有一个占位块 div#iosHead，高度 1092 css px = 364pt，正好等于原生 header cell 的高度；
//   原生那串卡只画到 243pt（72+101+70），剩下的 121pt 是空的 —— 画面上的「空白」就是它。
//   JSON 层剔除只能删卡片，删不掉这个 364 的高度（App 自己的 header 高度/meta 还在用它）。
// 做法：把宿主 cell 及其同级包装 UIView 的高度切到「最后一张卡的下边缘」，同时把 #iosHead 改成同样的 pt，
// 两边一起收，才不会出现「原生收了 H5 还留着」或反之。
// 注意：只在定时巡检里改 frame（不在任何 layout 回调里改），避免 1.10.0 那种递归。

static __weak UIView *gEssLive = nil;
static CGFloat gHeaderCutH = 0;
static NSInteger gCollapseRuns = 0;
static CGFloat gHeaderOrigH = 0;

static UIView *THSXHQFindEssentialsLive(UIView *root) {
    if (!root) return nil;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    NSInteger guard = 0;
    while (stack.count && guard < 30000) {
        guard++;
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([NSStringFromClass([v class]) hasSuffix:@"MarketEssentialsDSL"]) return v;
        [stack addObjectsFromArray:v.subviews];
    }
    return nil;
}

/// 返回塌陷后的 header 高度；<=0 表示这次没处理（不在行情页 / 没有点评卡 / 值不合理）
/// didChange 非空时返回「本轮是否真的动过视图」（用于 H5 侧的稳态早退）
CGFloat THSXHQCollapseHeaderEx(BOOL *didChange) {
    if (didChange) *didChange = NO;
    if (![THSXHQ shouldClean:@"review"]) return 0;
    UIWindow *key = THSXKeyWindow();
    if (!key) return 0;

    UIView *ess = gEssLive;
    if (!ess || !ess.window) {
        ess = THSXHQFindEssentialsLive(key);
        gEssLive = ess;
    }
    if (!ess) return 0;

    UIView *flex = ess.superview;
    if (!flex || [NSStringFromClass([flex class]) rangeOfString:@"Flex"].location == NSNotFound) return 0;

    UIView *cell = nil, *cur = flex;
    NSInteger up = 0;
    while (cur && up < 12) {
        if ([cur isKindOfClass:[UITableViewCell class]] || [cur isKindOfClass:[UICollectionViewCell class]]) {
            cell = cur;
            break;
        }
        cur = cur.superview;
        up++;
    }
    if (!cell) return 0;

    // 最后一张卡的下边缘（点评卡所在 Flex 的顶边）= 该保留的高度
    CGRect r = [cell convertRect:flex.bounds fromView:flex];
    CGFloat target = CGRectGetMinY(r);
    if (target < 80 || target > 600) return 0;
    if (gHeaderOrigH <= 0) gHeaderOrigH = cell.frame.size.height;

    gCollapseRuns++;
    BOOL touched = NO;
    if (!flex.hidden) { flex.hidden = YES; touched = YES; }

    if (fabs(cell.frame.size.height - target) > 1.0) {
        cell.clipsToBounds = YES;
        if ([cell isKindOfClass:[UITableViewCell class]]) {
            ((UITableViewCell *)cell).contentView.clipsToBounds = YES;
        } else if ([cell isKindOfClass:[UICollectionViewCell class]]) {
            ((UICollectionViewCell *)cell).contentView.clipsToBounds = YES;
        }
        CGRect f = cell.frame;
        f.size.height = target;
        cell.frame = f;
        touched = YES;
    }
    // 同高度的外层包装 UIView 一起收（否则那层仍然 364，挡住下面 H5 的点击）
    UIView *p = cell.superview;
    NSInteger pn = 0;
    while (p && pn < 3) {
        if ([p isKindOfClass:[UIScrollView class]] || [p isKindOfClass:[UITableView class]]) break;
        CGFloat ph = p.frame.size.height;
        if (fabs(ph - gHeaderOrigH) > 1.0) break;
        if (ph > target + 1.0) {
            CGRect pf = p.frame;
            pf.size.height = target;
            p.frame = pf;
            touched = YES;
        }
        p = p.superview;
        pn++;
    }
    gHeaderCutH = target;
    if (didChange) *didChange = touched;
    return target;
}

CGFloat THSXHQCollapseHeader(void) {
    return THSXHQCollapseHeaderEx(NULL);
}

#pragma mark - 巡检

/// 兜底：万一点评卡视图不是由 collapse 找到的那一个（例如换个入口进来），按类名藏掉。
/// 只藏内容，不碰尺寸 —— 尺寸统一由 THSXHQCollapseHeader 收。
+ (void)sweepView:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 18 || view.hidden) return;

    if ([NSStringFromClass([view class]) hasSuffix:@"MarketEssentialsDSL"] &&
        [self shouldClean:@"review"]) {
        view.hidden = YES;
        return;
    }
    for (UIView *sub in view.subviews) {
        [self sweepView:sub depth:depth + 1];
    }
}

+ (void)sweep {
    // 取证触发文件先查（即使放了 disable 急停，也还能导出报告）
    static NSInteger gSweepRuns = 0;
    if (gSweepRuns++ % 10 == 0) {
        @try { [self checkReportTrigger]; } @catch (__unused NSException *e) {}
    }

    if (THSXDisabled()) return;
    if (![self anyCleanEnabled]) return;
    UIWindow *key = THSXKeyWindow();
    if (!key) return;
    [self sweepView:key depth:0];
}

+ (void)startWatching {
    if (THSXDisabled()) {
        THSXLog(@"检测到 Documents/THSX/disable，全部清理不启用");
        return;
    }
    if (!gInstallNotes) gInstallNotes = [NSMutableArray array];
    THSXHQNote(@"纯巡检模式：不 hook 任何 App 方法（只隐藏 / 收高度 / 改 H5 占位）");
    if (gHQTimer) return;

    gHQTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!gHQTimer) return;
    dispatch_source_set_timer(gHQTimer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                              (uint64_t)(1.5 * NSEC_PER_SEC),
                              (uint64_t)(0.2 * NSEC_PER_SEC));
    dispatch_source_set_event_handler(gHQTimer, ^{
        @autoreleasepool {
            [self sweep];
        }
    });
    dispatch_resume(gHQTimer);
    THSXLog(@"HQ 巡检启动（清理块：%@）", [[self cleanTokens] componentsJoinedByString:@","]);
}

#pragma mark - 状态导出（功能包也能用，出问题时不必换装诊断包）

/// 拼一份当前状态摘要：版本 / 配置 / 行情页两侧的落实情况。
+ (NSString *)stateReport {
    NSMutableString *sb = [NSMutableString string];
    [sb appendFormat:@"THSX %@   build %s\n", THSX_VERSION, THSX_BUILD_STAMP];
    [sb appendFormat:@"生成时间: %@\n", [NSDate date]];

    [sb appendString:@"\n— 配置 —\n"];
    [sb appendFormat:@"hq-clean 生效块: %@\n", [[self cleanTokens] componentsJoinedByString:@","]];
    [sb appendFormat:@"h5-clean 生效块: %@\n", [[THSXWeb cleanTokens] componentsJoinedByString:@","]];
    [sb appendFormat:@"keep-tabs: %@\n", [[THSXTab keepTitles] componentsJoinedByString:@","]];
    [sb appendFormat:@"disable 急停: %@\n", THSXDisabled() ? @"存在（所有 hook 未装）" : @"无"];

    [sb appendString:@"\n— 行情页·原生 —\n"];
    UIWindow *key = THSXKeyWindow();
    UIView *ess = key ? THSXHQFindEssentialsLive(key) : nil;
    [sb appendFormat:@"点评卡视图: %@\n", ess ? THSXNameOf(ess) : @"没找到（可能不在行情页）"];
    [sb appendFormat:@"Flex 已隐藏: %@\n", (ess && ess.superview.hidden) ? @"是" : @"否"];
    [sb appendFormat:@"header 原始高度: %.0f   目标/当前: %.0f\n", gHeaderOrigH, gHeaderCutH];
    [sb appendFormat:@"塌陷执行次数: %ld\n", (long)gCollapseRuns];

    [sb appendString:@"\n— 行情页·H5 —\n"];
    [sb appendString:[THSXWeb idleDump]];
    [sb appendString:@"\n把这份文件发给我就能定位问题。\n"];
    return sb;
}

/// 触发方式：在 Documents/THSX/ 建一个空文件 report → 最多 15s 后生成 report-时间.txt
+ (void)checkReportTrigger {
    NSString *dir = [THSXHQConfigPath() stringByDeletingLastPathComponent];
    NSString *trigger = [dir stringByAppendingPathComponent:@"report"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:trigger]) return;

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *name = [NSString stringWithFormat:@"report-%@.txt", [df stringFromDate:[NSDate date]]];
    NSString *out = [dir stringByAppendingPathComponent:name];
    [[self stateReport] writeToFile:out atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:trigger error:NULL];
    THSXLog(@"已导出状态报告: %@", name);
}

@end

#pragma mark - 诊断：行情页结构扫描 v2

#if THSX_DIAG

static NSString *THSXHQFrameStr(CGRect r) {
    return [NSString stringWithFormat:@"{%.0f,%.0f %.0fx%.0f}", r.origin.x, r.origin.y, r.size.width, r.size.height];
}

static NSString *THSXHQCleanText(NSString *s, NSUInteger max) {
    if (![s isKindOfClass:[NSString class]] || s.length == 0) return @"";
    NSString *t = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    t = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (t.length > max) t = [[t substringToIndex:max] stringByAppendingString:@"…"];
    return t;
}

static NSString *THSXHQChainOf(UIView *view, NSInteger maxUp) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    UIView *cur = view.superview;
    NSInteger n = 0;
    while (cur && n < maxUp) {
        [names addObject:[NSString stringWithFormat:@"%@ %@", THSXNameOf(cur), THSXHQFrameStr(cur.frame)]];
        cur = cur.superview;
        n++;
    }
    return [names componentsJoinedByString:@" ⊂ "];
}

static NSArray<NSString *> *THSXHQAllClasses(void) {
    static NSArray<NSString *> *cache = nil;
    if (cache) return cache;
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return @[];
    Class *classes = (__unsafe_unretained Class *)malloc(sizeof(Class) * (size_t)count);
    if (!classes) return @[];
    count = objc_getClassList(classes, count);
    NSMutableArray<NSString *> *arr = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (int i = 0; i < count; i++) {
        const char *n = class_getName(classes[i]);
        if (!n) continue;
        NSString *str = [NSString stringWithUTF8String:n];
        if (str.length) [arr addObject:str];
    }
    free(classes);
    cache = [arr copy];
    return cache;
}

static void THSXHQGrabTexts(UIView *view, NSInteger depth, NSMutableArray<NSString *> *out) {
    if (!view || depth > 4 || out.count >= 5) return;
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = THSXHQCleanText(((UILabel *)view).text, 20);
        if (t.length) [out addObject:t];
    } else if ([view isKindOfClass:[UIButton class]]) {
        NSString *t = THSXHQCleanText([(UIButton *)view currentTitle], 20);
        if (t.length) [out addObject:t];
    }
    for (UIView *sub in view.subviews) {
        THSXHQGrabTexts(sub, depth + 1, out);
        if (out.count >= 5) return;
    }
}

/// 可见文字 + 祖先链：用来把屏幕上看到的「收盘点评 / 选股 / 打新日历」直接对回类名
static void THSXHQAppendAnchors(NSMutableString *sb, UIView *view, NSInteger depth,
                                NSMutableDictionary<NSString *, NSNumber *> *seen, NSInteger *budget) {
    if (!view || depth > 26 || *budget <= 0) return;
    if (!view.hidden && view.alpha > 0.05 && view.frame.size.width >= 6 && view.frame.size.height >= 6) {
        NSString *raw = nil;
        if ([view isKindOfClass:[UILabel class]]) raw = ((UILabel *)view).text;
        else if ([view isKindOfClass:[UIButton class]]) raw = [(UIButton *)view currentTitle];
        NSString *t = THSXHQCleanText(raw, 24);
        if (t.length >= 2 && !seen[t]) {
            seen[t] = @1;
            (*budget)--;
            [sb appendFormat:@"「%@」 %@ %@\n    ⊂ %@\n",
             t, THSXNameOf(view), THSXHQFrameStr(view.frame), THSXHQChainOf(view, 8)];
        }
    }
    for (UIView *sub in view.subviews) {
        THSXHQAppendAnchors(sb, sub, depth + 1, seen, budget);
        if (*budget <= 0) return;
    }
}

static void THSXHQAppendScrolls(NSMutableString *sb, UIView *view, NSInteger depth, NSInteger *count) {
    if (!view || depth > 26) return;
    NSString *cls = NSStringFromClass([view class]);

    if ([view isKindOfClass:[UIScrollView class]]) {
        (*count)++;
        UIScrollView *sv = (UIScrollView *)view;
        NSString *extra = @"";
        if ([sv isKindOfClass:[UITableView class]]) {
            UITableView *tv = (UITableView *)sv;
            NSMutableArray *rows = [NSMutableArray array];
            NSInteger ns = [tv numberOfSections];
            for (NSInteger i = 0; i < MIN(ns, 10); i++) [rows addObject:@([tv numberOfRowsInSection:i])];
            extra = [NSString stringWithFormat:@" 表 sections=%ld rows=%@ ds=%@",
                     (long)ns, [rows componentsJoinedByString:@","], THSXNameOf(tv.dataSource)];
        } else if ([sv isKindOfClass:[UICollectionView class]]) {
            UICollectionView *cv = (UICollectionView *)sv;
            NSMutableArray *items = [NSMutableArray array];
            NSInteger ns = [cv numberOfSections];
            for (NSInteger i = 0; i < MIN(ns, 10); i++) [items addObject:@([cv numberOfItemsInSection:i])];
            extra = [NSString stringWithFormat:@" 集合 sections=%ld items=%@ ds=%@ layout=%@",
                     (long)ns, [items componentsJoinedByString:@","],
                     THSXNameOf(cv.dataSource), THSXNameOf(cv.collectionViewLayout)];
        }
        [sb appendFormat:@"[滚动] %@ %@ content=%.0fx%.0f%@\n", THSXNameOf(view),
         THSXHQFrameStr(sv.frame), sv.contentSize.width, sv.contentSize.height, extra];

        NSArray *cells = nil;
        if ([sv isKindOfClass:[UITableView class]]) cells = ((UITableView *)sv).visibleCells;
        else if ([sv isKindOfClass:[UICollectionView class]]) cells = ((UICollectionView *)sv).visibleCells;
        NSInteger shown = 0;
        for (UIView *cell in cells) {
            if (shown >= 24) break;
            shown++;
            NSMutableArray<NSString *> *texts = [NSMutableArray array];
            THSXHQGrabTexts(cell, 0, texts);
            [sb appendFormat:@"   cell %@ x=%.0f y=%.0f w=%.0f h=%.0f %@\n", THSXNameOf(cell),
             cell.frame.origin.x, cell.frame.origin.y, cell.frame.size.width, cell.frame.size.height,
             texts.count ? [NSString stringWithFormat:@"文本=%@", [texts componentsJoinedByString:@"|"]] : @""];
            if (cells.count <= 6) {
                UIView *box = cell;
                if ([cell isKindOfClass:[UITableViewCell class]]) box = ((UITableViewCell *)cell).contentView;
                else if ([cell isKindOfClass:[UICollectionViewCell class]]) box = ((UICollectionViewCell *)cell).contentView;
                NSMutableArray<NSString *> *subs = [NSMutableArray array];
                for (UIView *sub in box.subviews) {
                    if (subs.count >= 8) break;
                    [subs addObject:[NSString stringWithFormat:@"%@ %@", THSXNameOf(sub), THSXHQFrameStr(sub.frame)]];
                }
                [sb appendFormat:@"       内含 %@\n", [subs componentsJoinedByString:@", "]];
            }
        }
    } else if ([cls containsString:@"WebView"] || [cls containsString:@"Webview"] || [cls containsString:@"Hummer"]) {
        NSString *url = @"";
        @try {
            id u = [view valueForKey:@"URL"];
            if (u) url = THSXHQCleanText([u description], 90);
        } @catch (NSException *e) {}
        [sb appendFormat:@"[H5] %@ %@ url=%@ 子视图=%lu\n", cls,
         THSXHQFrameStr(view.frame), url, (unsigned long)view.subviews.count];
    }

    for (UIView *sub in view.subviews) {
        THSXHQAppendScrolls(sb, sub, depth + 1, count);
    }
}

static void THSXHQAppendTree(NSMutableString *sb, UIView *view, NSInteger depth, NSInteger *budget) {
    if (!view || *budget <= 0 || depth > 22) return;
    (*budget)--;
    NSMutableString *pad = [NSMutableString string];
    for (NSInteger i = 0; i < depth && i < 14; i++) [pad appendString:@"  "];
    [sb appendFormat:@"%@%@ %@%@\n", pad, THSXNameOf(view), THSXHQFrameStr(view.frame),
     view.hidden ? @" hidden" : @""];
    for (UIView *sub in view.subviews) {
        THSXHQAppendTree(sb, sub, depth + 1, budget);
        if (*budget <= 0) return;
    }
}

static void THSXHQCountClasses(UIView *view, NSInteger depth, NSMutableDictionary<NSString *, NSNumber *> *counts) {
    if (!view || depth > 30) return;
    NSString *n = THSXNameOf(view);
    counts[n] = @([counts[n] integerValue] + 1);
    for (UIView *sub in view.subviews) {
        THSXHQCountClasses(sub, depth + 1, counts);
    }
}

@implementation THSXHQ (Diag)

+ (NSString *)scanReport {
    NSMutableString *sb = [NSMutableString string];
    [sb appendString:@"=== 行情页扫描 v2（THSX diag）===\n"];

    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    [sb appendFormat:@"时间: %@\n", [fmt stringFromDate:[NSDate date]]];

    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    [sb appendFormat:@"App: %@ %@ (build %@)\n",
     info[@"CFBundleName"] ?: @"?",
     info[@"CFBundleShortVersionString"] ?: @"?",
     info[@"CFBundleVersion"] ?: @"?"];
    [sb appendFormat:@"壳: %@  清理块: %@\n",
     NSClassFromString(@"THSXPanel") ? @"diag" : @"clean",
     [[THSXHQ cleanTokens] componentsJoinedByString:@","]];

    NSArray<UIWindow *> *wins = THSXAppWindows();
    [sb appendFormat:@"窗口: %lu 个\n", (unsigned long)wins.count];
    for (UIWindow *w in wins) {
        [sb appendFormat:@"  %@ level=%.0f hidden=%d key=%d root=%@\n",
         THSXHQFrameStr(w.bounds), w.windowLevel, w.hidden ? 1 : 0, w.isKeyWindow ? 1 : 0,
         THSXNameOf(w.rootViewController)];
    }

    [sb appendString:@"\n---------- 0. 清理状态 ----------\n"];
    if (gInstallNotes.count == 0) [sb appendString:@"（空）\n"];
    for (NSString *line in gInstallNotes) [sb appendFormat:@"%@\n", line];

    UIWindow *key = THSXKeyWindow();
    if (!key) {
        [sb appendString:@"\n拿不到 keyWindow\n"];
        return sb;
    }

    // ---------- 1. VC 链 ----------
    [sb appendString:@"\n---------- 1. VC 链 ----------\n"];
    NSMutableString *pad = [NSMutableString string];
    UIViewController *vc = key.rootViewController;
    UIView *root = key;
    NSInteger level = 0;
    while (vc && level < 12) {
        UIView *v = vc.isViewLoaded ? vc.view : nil;
        [sb appendFormat:@"%@%@ view=%@ %@ 子视图=%lu title=「%@」\n",
         pad, THSXNameOf(vc), THSXNameOf(v), v ? THSXHQFrameStr(v.frame) : @"-",
         (unsigned long)v.subviews.count, vc.title ?: @""];
        if (v && [NSStringFromClass([vc class]) containsString:@"HXHQ"]) root = v;
        [pad appendString:@"  "];

        UIViewController *next = vc.presentedViewController;
        if (!next) {
            if ([vc isKindOfClass:[UITabBarController class]]) {
                next = ((UITabBarController *)vc).selectedViewController;
            } else if ([vc isKindOfClass:[UINavigationController class]]) {
                next = ((UINavigationController *)vc).topViewController;
            } else {
                next = vc.childViewControllers.firstObject;
            }
        }
        vc = next;
        level++;
    }
    [sb appendFormat:@"\n扫描根: %@ %@\n", THSXNameOf(root), THSXHQFrameStr(root.frame)];

    // ---------- 2. 运行时类名关键字命中 ----------
    [sb appendString:@"\n---------- 2. 运行时类名（关键字命中，每条最多 22 个）----------\n"];
    NSArray<NSString *> *all = THSXHQAllClasses();
    [sb appendFormat:@"运行时类总数: %lu\n", (unsigned long)all.count];
    NSArray<NSString *> *keywords = @[@"Essentials", @"DSL", @"Market", @"Module"];
    for (NSString *kw in keywords) {
        NSMutableArray<NSString *> *hits = [NSMutableArray array];
        for (NSString *name in all) {
            if (hits.count >= 22) break;
            if (![name containsString:kw]) continue;
            BOOL relevant = [name containsString:@"HQ"] || [name containsString:@"HU"] ||
                            [name containsString:@"Market"] || [name containsString:@"DSL"];
            if (!relevant) continue;
            [hits addObject:THSXDisplayName(name)];
        }
        [sb appendFormat:@"[%@] %lu: %@\n", kw, (unsigned long)hits.count,
         hits.count ? [hits componentsJoinedByString:@", "] : @"无"];
    }

    // ---------- 3. 文本锚点 ----------
    [sb appendString:@"\n---------- 3. 可见文字锚点（文字 → 类名 → 祖先链）----------\n"];
    NSMutableDictionary<NSString *, NSNumber *> *seenTexts = [NSMutableDictionary dictionary];
    NSInteger anchorBudget = 110;
    THSXHQAppendAnchors(sb, root, 0, seenTexts, &anchorBudget);
    if (anchorBudget <= 0) [sb appendString:@"（已达上限，只截了前 110 条）\n"];

    // ---------- 4. 滚动容器 ----------
    [sb appendString:@"\n---------- 4. 滚动容器 / 表格 / 集合 / H5 ----------\n"];
    NSInteger scrollCount = 0;
    THSXHQAppendScrolls(sb, root, 0, &scrollCount);
    if (scrollCount == 0) [sb appendString:@"（扫描根下面没有 UIScrollView/UIScrollView 子类）\n"];

    // ---------- 5. 视图树 ----------
    [sb appendString:@"\n---------- 5. 视图树（最多 420 行）----------\n"];
    NSInteger treeBudget = 420;
    THSXHQAppendTree(sb, root, 0, &treeBudget);
    if (treeBudget <= 0) [sb appendString:@"（已截断）\n"];

    // ---------- 6. 类名直方图 ----------
    [sb appendString:@"\n---------- 6. 视图类名直方图（Top 100）----------\n"];
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
    THSXHQCountClasses(root, 0, counts);
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *name in counts) {
        [lines addObject:[NSString stringWithFormat:@"%06ld %@", (long)[counts[name] integerValue], name]];
    }
    [lines sortUsingSelector:@selector(compare:)];
    NSInteger shown = 0;
    for (NSInteger i = (NSInteger)lines.count - 1; i >= 0 && shown < 100; i--, shown++) {
        [sb appendFormat:@"  %@\n", lines[(NSUInteger)i]];
    }

    // ---------- 7. 原生「收盘点评」卡 ----------
    [sb appendString:@"\n---------- 7. 原生卡（MarketEssentialsDSL）----------\n"];
    [sb appendString:[THSXWeb nativeDump]];

    // ---------- 7b. 头部塌陷状态 ----------
    [sb appendString:@"\n---------- 7b. 头部塌陷（点评卡留白）----------\n"];
    [sb appendFormat:@"review 清理: %@   执行 %ld 次   原始 header: %.0f   目标: %.0f\n",
     [self shouldClean:@"review"] ? @"开" : @"关", (long)gCollapseRuns, gHeaderOrigH, gHeaderCutH];
    UIView *liveEss = gEssLive;
    if (!liveEss) liveEss = THSXHQFindEssentialsLive(root);
    if (liveEss && liveEss.superview) {
        UIView *flex = liveEss.superview;
        CGFloat flexY = flex.frame.origin.y;
        UIView *cell = nil, *anc = flex;
        NSInteger u = 0;
        while (anc && u < 12) {
            if ([anc isKindOfClass:[UITableViewCell class]] || [anc isKindOfClass:[UICollectionViewCell class]]) {
                cell = anc;
                break;
            }
            anc = anc.superview;
            u++;
        }
        [sb appendFormat:@"Flex %@ hidden=%d   Flex.y=%.0f\n",
         THSXHQFrameStr(flex.frame), flex.hidden ? 1 : 0, flexY];
        if (cell) {
            [sb appendFormat:@"宿主 cell 高=%.0f   %@\n", cell.frame.size.height,
             fabs(cell.frame.size.height - flexY) < 1.5 ? @"已对齐" : @"未对齐（可能被 App 重设）"];
            UIView *wrap = cell.superview;
            if (wrap) [sb appendFormat:@"外层 %@ 高=%.0f\n", THSXNameOf(wrap), wrap.frame.size.height];
        }
    } else {
        [sb appendString:@"（没找到活的点评卡，塌陷未介入）\n"];
    }
    [sb appendString:@"H5: div#iosHead 由 THSXWeb 校正为 目标 × (innerWidth / webView 宽度) px（页面变化时全量注入，稳态下每 6s 心跳校验，见 7d）\n"];

    // ---------- 7d. 稳态早退状态 ----------
    [sb appendString:@"\n--- 7d. 巡检省电（稳态早退）---\n"];
    [sb appendString:[THSXWeb idleDump]];

    // ---------- 8. H5 DOM ----------
    [sb appendString:@"\n---------- 8. H5 DOM（JSON）----------\n"];
    [sb appendString:[THSXWeb lastDOMDump]];
    [sb appendString:@"\n"];

    return sb;
}

@end

#endif
