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
#import "THSXWeb.h"
#import <objc/runtime.h>

static dispatch_source_t gHQTimer = nil;
static BOOL gHooksInstalled = NO;
static NSMutableArray<NSString *> *gInstallNotes = nil;
static BOOL gReviewHooked = NO, gFuncModuleHooked = NO, gFuncViewHooked = NO, gEssentialsHooked = NO;

/// Swift 类在运行时的名字是 _TtC20HXHQMarketEssentials20MarketEssentialsDSL，
/// NSClassFromString(@"HXHQMarketEssentials.MarketEssentialsDSL") 拿不到，只能按后缀扫。
static Class THSXClassBySuffix(NSString *suffix) {
    static NSArray<NSString *> *cache = nil;
    static NSMutableDictionary<NSString *, NSString *> *map = nil;
    if (!cache) {
        NSMutableArray<NSString *> *arr = [NSMutableArray array];
        int count = objc_getClassList(NULL, 0);
        if (count > 0) {
            Class *classes = (__unsafe_unretained Class *)malloc(sizeof(Class) * (size_t)count);
            if (classes) {
                count = objc_getClassList(classes, count);
                for (int i = 0; i < count; i++) {
                    const char *n = class_getName(classes[i]);
                    if (!n) continue;
                    NSString *s = [NSString stringWithUTF8String:n];
                    if (s.length) [arr addObject:s];
                }
                free(classes);
            }
        }
        cache = [arr copy];
        map = [NSMutableDictionary dictionary];
    }
    if (!suffix.length) return Nil;
    NSString *hit = map[suffix];
    if (hit) return NSClassFromString(hit);
    for (NSString *name in cache) {
        if ([name hasSuffix:suffix]) { map[suffix] = name; return NSClassFromString(name); }
    }
    return Nil;
}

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
        THSXHQNote([NSString stringWithFormat:@"  缺少方法 %@ -%@", NSStringFromClass(cls), selName]);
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

#pragma mark - 收盘点评卡（Swift：HXHQMarketEssentials.MarketEssentialsDSL）

static CGSize (*gOrigEssentialsSize)(id, SEL, CGSize);

static CGSize HK_EssentialsSize(id self, SEL _cmd, CGSize size) {
    if ([THSXHQ shouldClean:@"review"]) {
        CGSize z = CGSizeMake(size.width, 0.0);
        return z;
    }
    return gOrigEssentialsSize ? gOrigEssentialsSize(self, _cmd, size) : size;
}

#pragma mark - 安装 / 巡检

+ (void)installHooks {
    if (!gInstallNotes) gInstallNotes = [NSMutableArray array];

    if (!gReviewHooked) {
        Class review = NSClassFromString(@"HXHQMarketReviewCard");
        if (review) {
            gReviewHooked = YES;
            THSXHQNote(@"HXHQMarketReviewCard 存在（旧版 DSL 卡，本版可能未使用）");
            THSXHQSwap(review, @"getCardHeight", (IMP)HK_ReviewHeight, (IMP *)&gOrigReviewHeight);
            THSXHQSwap(review, @"sizeThatFits:", (IMP)HK_ReviewSizeThatFits, (IMP *)&gOrigReviewSizeThatFits);
            THSXHQSwap(review, @"needShowCommnetView", (IMP)HK_ReviewNeedComment, (IMP *)&gOrigReviewNeedComment);
            THSXHQSwap(review, @"needShowReviewView", (IMP)HK_ReviewNeedReview, (IMP *)&gOrigReviewNeedReview);
            THSXHQSwap(review, @"setupUI", (IMP)HK_ReviewSetupUI, (IMP *)&gOrigReviewSetupUI);
            THSXHQSwap(review, @"updateViews", (IMP)HK_ReviewUpdateViews, (IMP *)&gOrigReviewUpdateViews);
            THSXHQSwap(review, @"onDSLPageAppeared", (IMP)HK_ReviewPageAppeared, (IMP *)&gOrigReviewPageAppeared);
            THSXHQSwap(review, @"requestComment", (IMP)HK_ReviewRequestComment, (IMP *)&gOrigReviewRequestComment);
        }
    }

    if (!gFuncModuleHooked) {
        Class funcModule = NSClassFromString(@"HXHQHUFunctionsModule");
        if (funcModule) {
            gFuncModuleHooked = YES;
            THSXHQSwap(funcModule, @"contentHeight", (IMP)HK_FuncModuleHeight, (IMP *)&gOrigFuncModuleHeight);
            THSXHQSwap(funcModule, @"cellForModule", (IMP)HK_FuncModuleCell, (IMP *)&gOrigFuncModuleCell);
            THSXHQSwap(funcModule, @"startRequest", (IMP)HK_FuncModuleStartRequest, (IMP *)&gOrigFuncModuleStartRequest);
        }
    }

    if (!gFuncViewHooked) {
        Class funcView = NSClassFromString(@"HXHQHUFunctionsView");
        if (funcView) {
            gFuncViewHooked = YES;
            THSXHQSwap(funcView, @"contentHeight", (IMP)HK_FuncViewHeight, (IMP *)&gOrigFuncViewHeight);
            THSXHQSwap(funcView, @"layoutSubviews", (IMP)HK_FuncViewLayout, (IMP *)&gOrigFuncViewLayout);
        }
    }

    // Swift 类可能随动态库延迟加载，所以这里每次巡检都补一次（成功后打标）
    if (!gEssentialsHooked) {
        Class essentials = THSXClassBySuffix(@"MarketEssentialsDSL");
        if (essentials) {
            gEssentialsHooked = YES;
            THSXHQSwap(essentials, @"sizeThatFits:", (IMP)HK_EssentialsSize, (IMP *)&gOrigEssentialsSize);
            THSXHQNote([NSString stringWithFormat:@"已挂 %@ -sizeThatFits:（收盘点评卡压 0）",
                        NSStringFromClass(essentials)]);
        }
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
    if (!gEssentialsHooked) [self installHooks];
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

    [sb appendString:@"\n---------- 0. hook 安装记录 ----------\n"];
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
    NSArray<NSString *> *keywords = @[@"Review", @"Comment", @"DaPan", @"HUFunctions",
                                      @"HUModule", @"HQModule", @"Module", @"DSL"];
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

    // ---------- 8. H5 DOM ----------
    [sb appendString:@"\n---------- 8. H5 DOM（JSON）----------\n"];
    [sb appendString:[THSXWeb lastDOMDump]];
    [sb appendString:@"\n"];

    return sb;
}

@end

#endif
