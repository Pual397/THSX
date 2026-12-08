//
//  THSXHQ.m
//  行情页清理
//
//  为什么这么做：
//  「收盘点评」那张卡是 DSL 组件 HXHQMarketReviewCard，自己算高度（getCardHeight / sizeThatFits:）；
//  「选股 / 打新日历 / ETF基金 / 同花顺热榜 / 大盘回顾」那一排是 HU 模块 HXHQHUFunctionsModule，
//  内部装 HXHQHUFunctionsView（横向 UICollectionView）。这两块都由 App 按服务端数据自绘，不是写死的
//  视图，所以只能从"类 + 高度"这一层下手：把两类对象的高度压到 0、内容藏掉，布局自然塌陷。
//
//  安全边界：所有 hook 只做「返回 0 / NO / 隐藏 / 不请求」，
//  最坏结果是「没变化」，不会崩、不会改数据结构。
//

#import "THSXHQ.h"
#import "THSXCore.h"
#import <objc/runtime.h>

static dispatch_source_t gHQTimer = nil;
static BOOL gHooksInstalled = NO;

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

@implementation THSXHQ

+ (NSArray<NSString *> *)cleanTokens {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (gTokens && now - gTokensAt < 2.0) return gTokens;

    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *path = THSXHQConfigPath();
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (content == nil) {
        // 没配过 -> 默认两块都清
        [out addObject:@"review"];
        [out addObject:@"functions"];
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
    NSString *text = on ? @"# 行情页要清理的块：review=收盘点评卡片，functions=功能宫格\nreview\nfunctions\n"
                        : @"# 空 = 行情页保持原样\n";
    [text writeToFile:THSXHQConfigPath() atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    THSXHQResetTokenCache();
    THSXLog(@"HQ 清理开关 -> %@", on ? @"开" : @"关");
}

#pragma mark - hook 小工具

static void THSXHQSwap(Class cls, NSString *selName, IMP newImp, IMP *outOrig) {
    if (!cls) return;
    SEL sel = NSSelectorFromString(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        THSXLog(@"HQ 跳过（类里没有这个方法）%@ -%@", NSStringFromClass(cls), selName);
        return;
    }
    if (outOrig) *outOrig = method_getImplementation(m);
    method_setImplementation(m, newImp);
}

static void THSXHideIfNeeded(UIView *view) {
    if (!view || view.hidden) return;
    view.hidden = YES;
}

#pragma mark - 收盘点评卡片（HXHQMarketReviewCard）

static double (*gOrigReviewHeight)(id, SEL);
static CGSize (*gOrigReviewSizeThatFits)(id, SEL, CGSize);
static BOOL (*gOrigReviewNeedComment)(id, SEL);
static BOOL (*gOrigReviewNeedReview)(id, SEL);
static void (*gOrigReviewSetupUI)(id, SEL);
static void (*gOrigReviewUpdateViews)(id, SEL);
static void (*gOrigReviewPageAppeared)(id, SEL);
static void (*gOrigReviewRequestComment)(id, SEL);

static double HK_ReviewHeight(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"review"]) return 0.0;
    return gOrigReviewHeight ? gOrigReviewHeight(self, _cmd) : 0.0;
}

static CGSize HK_ReviewSizeThatFits(id self, SEL _cmd, CGSize size) {
    if ([THSXHQ shouldClean:@"review"]) return CGSizeMake(size.width, 0.0);
    if (gOrigReviewSizeThatFits) return gOrigReviewSizeThatFits(self, _cmd, size);
    return size;
}

static BOOL HK_ReviewNeedComment(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"review"]) return NO;
    return gOrigReviewNeedComment ? gOrigReviewNeedComment(self, _cmd) : NO;
}

static BOOL HK_ReviewNeedReview(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"review"]) return NO;
    return gOrigReviewNeedReview ? gOrigReviewNeedReview(self, _cmd) : NO;
}

static void HK_ReviewSetupUI(id self, SEL _cmd) {
    if (gOrigReviewSetupUI) gOrigReviewSetupUI(self, _cmd);
    if ([THSXHQ shouldClean:@"review"]) THSXHideIfNeeded((UIView *)self);
}

static void HK_ReviewUpdateViews(id self, SEL _cmd) {
    if (gOrigReviewUpdateViews) gOrigReviewUpdateViews(self, _cmd);
    if ([THSXHQ shouldClean:@"review"]) THSXHideIfNeeded((UIView *)self);
}

static void HK_ReviewPageAppeared(id self, SEL _cmd) {
    if (gOrigReviewPageAppeared) gOrigReviewPageAppeared(self, _cmd);
    if ([THSXHQ shouldClean:@"review"]) THSXHideIfNeeded((UIView *)self);
}

static void HK_ReviewRequestComment(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"review"]) return;   // 不拉数据，卡片保持空
    if (gOrigReviewRequestComment) gOrigReviewRequestComment(self, _cmd);
}

#pragma mark - 功能宫格（HXHQHUFunctionsModule / HXHQHUFunctionsView）

static double (*gOrigFuncModuleHeight)(id, SEL);
static id (*gOrigFuncModuleCell)(id, SEL);
static void (*gOrigFuncModuleStartRequest)(id, SEL);
static double (*gOrigFuncViewHeight)(id, SEL);
static void (*gOrigFuncViewLayout)(id, SEL);

static double HK_FuncModuleHeight(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"functions"]) return 0.0;
    return gOrigFuncModuleHeight ? gOrigFuncModuleHeight(self, _cmd) : 0.0;
}

static id HK_FuncModuleCell(id self, SEL _cmd) {
    id cell = gOrigFuncModuleCell ? gOrigFuncModuleCell(self, _cmd) : nil;
    if ([THSXHQ shouldClean:@"functions"] && [cell isKindOfClass:[UIView class]]) {
        THSXHideIfNeeded((UIView *)cell);
    }
    return cell;
}

static void HK_FuncModuleStartRequest(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"functions"]) return;   // 不拉宫格数据
    if (gOrigFuncModuleStartRequest) gOrigFuncModuleStartRequest(self, _cmd);
}

static double HK_FuncViewHeight(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"functions"]) return 0.0;
    return gOrigFuncViewHeight ? gOrigFuncViewHeight(self, _cmd) : 0.0;
}

static void HK_FuncViewLayout(id self, SEL _cmd) {
    if (gOrigFuncViewLayout) gOrigFuncViewLayout(self, _cmd);
    if ([THSXHQ shouldClean:@"functions"]) THSXHideIfNeeded((UIView *)self);
}

#pragma mark - 安装 / 巡检

+ (void)installHooks {
    if (gHooksInstalled) return;
    gHooksInstalled = YES;

    Class review = NSClassFromString(@"HXHQMarketReviewCard");
    if (review) {
        THSXHQSwap(review, @"getCardHeight", (IMP)HK_ReviewHeight, (IMP *)&gOrigReviewHeight);
        THSXHQSwap(review, @"sizeThatFits:", (IMP)HK_ReviewSizeThatFits, (IMP *)&gOrigReviewSizeThatFits);
        THSXHQSwap(review, @"needShowCommnetView", (IMP)HK_ReviewNeedComment, (IMP *)&gOrigReviewNeedComment);
        THSXHQSwap(review, @"needShowReviewView", (IMP)HK_ReviewNeedReview, (IMP *)&gOrigReviewNeedReview);
        THSXHQSwap(review, @"setupUI", (IMP)HK_ReviewSetupUI, (IMP *)&gOrigReviewSetupUI);
        THSXHQSwap(review, @"updateViews", (IMP)HK_ReviewUpdateViews, (IMP *)&gOrigReviewUpdateViews);
        THSXHQSwap(review, @"onDSLPageAppeared", (IMP)HK_ReviewPageAppeared, (IMP *)&gOrigReviewPageAppeared);
        THSXHQSwap(review, @"requestComment", (IMP)HK_ReviewRequestComment, (IMP *)&gOrigReviewRequestComment);
        THSXLog(@"HQ 已挂 HXHQMarketReviewCard（收盘点评卡片）");
    } else {
        THSXLog(@"HQ 没找到 HXHQMarketReviewCard");
    }

    Class funcModule = NSClassFromString(@"HXHQHUFunctionsModule");
    if (funcModule) {
        THSXHQSwap(funcModule, @"contentHeight", (IMP)HK_FuncModuleHeight, (IMP *)&gOrigFuncModuleHeight);
        THSXHQSwap(funcModule, @"cellForModule", (IMP)HK_FuncModuleCell, (IMP *)&gOrigFuncModuleCell);
        THSXHQSwap(funcModule, @"startRequest", (IMP)HK_FuncModuleStartRequest, (IMP *)&gOrigFuncModuleStartRequest);
        THSXLog(@"HQ 已挂 HXHQHUFunctionsModule（功能宫格模块）");
    } else {
        THSXLog(@"HQ 没找到 HXHQHUFunctionsModule");
    }

    Class funcView = NSClassFromString(@"HXHQHUFunctionsView");
    if (funcView) {
        THSXHQSwap(funcView, @"contentHeight", (IMP)HK_FuncViewHeight, (IMP *)&gOrigFuncViewHeight);
        THSXHQSwap(funcView, @"layoutSubviews", (IMP)HK_FuncViewLayout, (IMP *)&gOrigFuncViewLayout);
        THSXLog(@"HQ 已挂 HXHQHUFunctionsView（宫格视图）");
    } else {
        THSXLog(@"HQ 没找到 HXHQHUFunctionsView");
    }
}

/// 兜底巡检：hook 没覆盖到的实例（例如 hook 装好之前就已创建），按类名藏掉
+ (void)sweepView:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 16 || view.hidden) return;

    NSString *cls = NSStringFromClass([view class]);
    if ([cls hasSuffix:@"HXHQMarketReviewCard"] && [self shouldClean:@"review"]) {
        view.hidden = YES;
        return;
    }
    if (([cls hasSuffix:@"HXHQHUFunctionsView"] || [cls hasSuffix:@"HXHQHUFunctionsCell"]) &&
        [self shouldClean:@"functions"]) {
        view.hidden = YES;
        return;
    }
    for (UIView *sub in view.subviews) {
        [self sweepView:sub depth:depth + 1];
    }
}

+ (void)sweep {
    if (![self anyCleanEnabled]) return;
    UIWindow *key = THSXKeyWindow();
    if (!key) return;
    [self sweepView:key depth:0];
}

+ (void)startWatching {
    [self installHooks];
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

@end

#pragma mark - 诊断：行情页结构扫描

#if THSX_DIAG

static NSString *THSXHQFrame(CGRect r) {
    return [NSString stringWithFormat:@"{%.0f,%.0f %.0fx%.0f}", r.origin.x, r.origin.y, r.size.width, r.size.height];
}

static void THSXHQAppendAncestors(NSMutableString *sb, UIView *view, NSInteger maxUp) {
    UIView *cur = view.superview;
    NSInteger n = 0;
    while (cur && n < maxUp) {
        [sb appendFormat:@"      ↑ %@ %@ hidden=%d alpha=%.2f\n",
         THSXNameOf(cur), THSXHQFrame(cur.frame), cur.hidden ? 1 : 0, cur.alpha];
        cur = cur.superview;
        n++;
    }
}

static void THSXHQAppendTree(NSMutableString *sb, UIView *view, NSInteger depth, NSInteger *budget) {
    if (!view || *budget <= 0) return;
    NSString *cls = NSStringFromClass([view class]);
    BOOL interesting = [cls containsString:@"HXHQ"] || [cls containsString:@"DSL"] ||
                       [cls containsString:@"Hummer"] || [cls containsString:@"StockModule"];
    if (interesting) {
        (*budget)--;
        NSMutableString *pad = [NSMutableString string];
        for (NSInteger i = 0; i < depth; i++) [pad appendString:@"  "];
        [sb appendFormat:@"%@%@ %@ hidden=%d alpha=%.2f\n",
         pad, cls, THSXHQFrame(view.frame), view.hidden ? 1 : 0, view.alpha];

        // 带文字的一层顺手打出来（判断是不是「收盘点评」那块）
        if ([view isKindOfClass:[UILabel class]]) {
            NSString *t = ((UILabel *)view).text;
            if (t.length) [sb appendFormat:@"%@   text=「%@」\n", pad, t.length > 40 ? [t substringToIndex:40] : t];
        }
    }
    if (depth > 14) return;
    for (UIView *sub in view.subviews) {
        THSXHQAppendTree(sb, sub, depth + 1, budget);
        if (*budget <= 0) return;
    }
}

static void THSXHQAppendTables(NSMutableString *sb, UIView *view, NSInteger depth, NSInteger *found) {
    if (!view || depth > 12) return;
    if ([view isKindOfClass:[UITableView class]]) {
        UITableView *tv = (UITableView *)view;
        (*found)++;
        [sb appendFormat:@"表 %@ %@ 行数=%ld dataSource=%@\n",
         THSXNameOf(tv), THSXHQFrame(tv.frame),
         (long)[tv numberOfRowsInSection:0],
         THSXNameOf(tv.dataSource)];
        for (UITableViewCell *cell in tv.visibleCells) {
            NSMutableArray<NSString *> *names = [NSMutableArray array];
            for (UIView *sub in cell.contentView.subviews) {
                [names addObject:NSStringFromClass([sub class])];
            }
            [sb appendFormat:@"   行 h=%.1f cell=%@ 内含=%@\n",
             cell.frame.size.height, THSXNameOf(cell),
             [names componentsJoinedByString:@","]];
        }
    }
    for (UIView *sub in view.subviews) {
        THSXHQAppendTables(sb, sub, depth + 1, found);
    }
}

@implementation THSXHQ (Diag)

+ (NSString *)scanReport {
    NSMutableString *sb = [NSMutableString string];
    [sb appendString:@"=== 行情页扫描（THSX diag） ===\n"];

    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    [sb appendFormat:@"时间: %@\n", [fmt stringFromDate:[NSDate date]]];
    [sb appendFormat:@"清理块: %@\n\n", [[THSXHQ cleanTokens] componentsJoinedByString:@","]];

    UIWindow *key = THSXKeyWindow();
    if (!key) {
        [sb appendString:@"拿不到 keyWindow\n"];
        return sb;
    }

    // 1. VC 链
    [sb appendString:@"---------- 1. VC 链 ----------\n"];
    NSMutableString *pad = [NSMutableString string];
    UIViewController *vc = key.rootViewController;
    NSInteger level = 0;
    while (vc && level < 10) {
        [sb appendFormat:@"%@%@ title=「%@」 presented=%@\n",
         pad, THSXNameOf(vc), vc.title ?: @"", vc.presentedViewController ? THSXNameOf(vc.presentedViewController) : @"-"];
        [pad appendString:@"  "];
        UIViewController *next = vc.presentedViewController;
        if (!next) {
            next = vc.childViewControllers.firstObject;
            if ([vc isKindOfClass:[UITabBarController class]]) {
                next = ((UITabBarController *)vc).selectedViewController;
            } else if ([vc isKindOfClass:[UINavigationController class]]) {
                next = ((UINavigationController *)vc).topViewController;
            }
        }
        vc = next;
        level++;
    }

    // 2. 底栏标题
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
    if ([tabVC isKindOfClass:[UITabBarController class]]) {
        UITabBarController *tc = (UITabBarController *)tabVC;
        [sb appendFormat:@"\n底栏: selected=%lu 标题=「%@」\n",
         (unsigned long)tc.selectedIndex, tc.selectedViewController.tabBarItem.title ?: @""];
        for (NSUInteger i = 0; i < tc.viewControllers.count; i++) {
            [sb appendFormat:@"  [%lu] 「%@」 %@\n", (unsigned long)i,
             tc.viewControllers[i].tabBarItem.title ?: @"",
             THSXNameOf(tc.viewControllers[i])];
        }
    }

    // 3. 目标类命中 + 祖先链
    [sb appendString:@"\n---------- 2. 目标类命中 ----------\n"];
    NSMutableArray<UIView *> *hits = [NSMutableArray array];
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:key];
    NSInteger guard = 0;
    while (stack.count && guard < 20000) {
        guard++;
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        NSString *cls = NSStringFromClass([v class]);
        if ([cls containsString:@"MarketReviewCard"] || [cls containsString:@"DaPanComment"] ||
            [cls containsString:@"HUFunctions"] || [cls containsString:@"MarketReviewModel"]) {
            [hits addObject:v];
        }
        [stack addObjectsFromArray:v.subviews];
    }
    if (hits.count == 0) {
        [sb appendString:@"（一个都没找到 —— 说明这块不是常驻视图，或还没渲染出来）\n"];
    }
    for (UIView *v in hits) {
        [sb appendFormat:@"%@ %@ hidden=%d alpha=%.2f window=%@\n",
         NSStringFromClass([v class]), THSXHQFrame(v.frame), v.hidden ? 1 : 0, v.alpha,
         v.window ? @"有" : @"无"];
        THSXHQAppendAncestors(sb, v, 6);
    }

    // 4. 表格行（模块化行情页会走这里）
    [sb appendString:@"\n---------- 3. 表格 ----------\n"];
    NSInteger tableCount = 0;
    THSXHQAppendTables(sb, key, 0, &tableCount);
    if (tableCount == 0) [sb appendString:@"（没有 UITableView 可见）\n"];

    // 5. HXHQ / DSL 视图树
    [sb appendString:@"\n---------- 4. HXHQ / DSL 视图（最多 150 条）----------\n"];
    NSInteger budget = 150;
    THSXHQAppendTree(sb, key, 0, &budget);
    if (budget > 0) [sb appendString:@"（没有更多）\n"];

    return sb;
}

@end

#endif
