//
//  THSXDetailProbe.m
//  诊断包专用：详情页底部空白自动探针（详见 .h）
//

#import "THSXDetailProbe.h"
#import "THSXDiag.h"
#import "THSXCore.h"
#import <objc/message.h>
#import <math.h>

static dispatch_source_t gDetailTimer = nil;
static NSString *gLastAnomalySig = nil;
static NSTimeInterval gLastAnomalyAt = 0;

#pragma mark - 小工具

static NSString *DPFrameIn(UIView *v, UIWindow *w) {
    if (!v || !w) return @"?";
    CGRect r = [v convertRect:v.bounds toView:w];
    return [NSString stringWithFormat:@"(%.0f,%.0f %.0fx%.0f)",
            r.origin.x, r.origin.y, r.size.width, r.size.height];
}

static NSString *DPColorStr(UIColor *c) {
    if (!c) return @"nil";
    if ([c isEqual:[UIColor clearColor]]) return @"clear";
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if ([c getRed:&r green:&g blue:&b alpha:&a]) {
        return [NSString stringWithFormat:@"#%02X%02X%02X/a%.2f",
                (int)lround(r * 255), (int)lround(g * 255), (int)lround(b * 255), a];
    }
    return c.description;
}

static UIButton *DPFindButton(UIView *root, NSString *title, NSInteger depth) {
    if (!root || depth > 30) return nil;
    if ([root isKindOfClass:[UIButton class]]) {
        NSString *t = ((UIButton *)root).titleLabel.text;
        if (t.length && [t isEqualToString:title]) return (UIButton *)root;
    }
    for (UIView *sub in root.subviews) {
        UIButton *r = DPFindButton(sub, title, depth + 1);
        if (r) return r;
    }
    return nil;
}

static UIViewController *DPTopVC(UIViewController *vc) {
    NSInteger guard = 0;
    while (vc && guard++ < 24) {
        if (vc.presentedViewController) { vc = vc.presentedViewController; continue; }
        if ([vc isKindOfClass:[UITabBarController class]]) {
            UIViewController *sel = ((UITabBarController *)vc).selectedViewController;
            if (sel) { vc = sel; continue; }
        }
        if ([vc isKindOfClass:[UINavigationController class]]) {
            UIViewController *top = ((UINavigationController *)vc).topViewController;
            if (top) { vc = top; continue; }
        }
        break;
    }
    return vc;
}

static NSString *DPParentChain(UIViewController *vc) {
    NSMutableArray<NSString *> *a = [NSMutableArray array];
    UIViewController *c = vc;
    NSInteger n = 0;
    while (c && n++ < 12) {
        [a addObject:THSXNameOf(c)];
        c = c.parentViewController ?: c.presentingViewController;
    }
    return [a componentsJoinedByString:@" ↑ "];
}

static NSString *DPScrollReport(UIView *root, UIWindow *key, BOOL *insetBigOut) {
    if (insetBigOut) *insetBigOut = NO;
    NSMutableString *sb = [NSMutableString string];
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    NSInteger guard = 0;
    while (stack.count && guard++ < 8000) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:[UIScrollView class]] && v.bounds.size.height > 150) {
            UIScrollView *sv = (UIScrollView *)v;
            if (insetBigOut && sv.contentInset.bottom >= 60.0) *insetBigOut = YES;
            [sb appendFormat:@"  %@ %@ inset(t%.0f b%.0f) adjusted(b%.0f) contentSize=%.0fx%.0f offsetY=%.0f\n",
             THSXNameOf(sv), DPFrameIn(sv, key),
             sv.contentInset.top, sv.contentInset.bottom,
             sv.adjustedContentInset.bottom,
             sv.contentSize.width, sv.contentSize.height,
             sv.contentOffset.y];
        }
        for (UIView *sub in v.subviews) [stack addObject:sub];
    }
    return sb.length ? sb : [NSMutableString stringWithString:@"  （无）\n"];
}

static NSString *DPBottomViews(UIWindow *key) {
    CGFloat kh = key.bounds.size.height;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:key];
    NSInteger guard = 0;
    while (stack.count && guard++ < 20000) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        for (UIView *sub in v.subviews) [stack addObject:sub];
        if (v == key) continue;
        if (v.hidden || v.alpha < 0.05) continue;
        CGRect r = [v convertRect:v.bounds toView:key];
        if (r.size.height < 6 || r.size.width < 80) continue;
        if (r.origin.y + r.size.height < kh - 130) continue;
        if (r.origin.y > kh) continue;
        [lines addObject:[NSString stringWithFormat:@"  %@ %@ bg=%@ h=%d a=%.2f 父=%@",
                          THSXNameOf(v), DPFrameIn(v, key), DPColorStr(v.backgroundColor),
                          (int)v.hidden, v.alpha, THSXNameOf(v.superview)]];
    }
    if (lines.count > 48) [lines removeObjectsInRange:NSMakeRange(48, lines.count - 48)];
    if (lines.count == 0) return @"  （无）\n";
    return [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}

static NSString *DPHitChain(UIWindow *key, CGPoint p) {
    UIView *hit = [key hitTest:p withEvent:nil];
    if (!hit) return @"    （未命中）";
    NSMutableArray<NSString *> *a = [NSMutableArray array];
    UIView *v = hit;
    NSInteger n = 0;
    while (v && n++ < 8) {
        [a addObject:[NSString stringWithFormat:@"%@ %@ h=%d bg=%@",
                      THSXNameOf(v), DPFrameIn(v, key), (int)v.hidden, DPColorStr(v.backgroundColor)]];
        v = v.superview;
    }
    return [@"    " stringByAppendingString:[a componentsJoinedByString:@"\n    ⊂ "]];
}

#pragma mark - 报告

/// 生成详情页底部报告。flags 非空时带回「可疑点」摘要（无异常则 *flags = nil）
static NSString *DPBuildReport(UIWindow *key, UIButton *order, NSString **flags) {
    if (flags) *flags = nil;
    NSMutableString *sb = [NSMutableString string];
    CGFloat kh = key.bounds.size.height;
    CGFloat kw = key.bounds.size.width;

    [sb appendFormat:@"=== THSX %@ 详情页底部探测 ===\n", THSX_VERSION];
    [sb appendFormat:@"时间: %@\n", [NSDate date]];

    [sb appendFormat:@"\n— 窗口 —\n"];
    [sb appendFormat:@"keyWindow %@ bounds=%.0fx%.0f safeArea(t%.0f b%.0f l%.0f r%.0f) bg=%@\n",
     THSXNameOf(key), kw, kh,
     key.safeAreaInsets.top, key.safeAreaInsets.bottom,
     key.safeAreaInsets.left, key.safeAreaInsets.right, DPColorStr(key.backgroundColor)];

    UIViewController *rootVC = key.rootViewController;
    UIViewController *topVC = DPTopVC(rootVC);
    [sb appendFormat:@"\n— VC 链 —\n"];
    [sb appendFormat:@"rootVC: %@\n", THSXNameOf(rootVC)];
    [sb appendFormat:@"顶层可见 VC: %@\n", THSXNameOf(topVC)];
    [sb appendFormat:@"  顶层 VC 父链: %@\n", DPParentChain(topVC)];
    if ([topVC isKindOfClass:[UIViewController class]]) {
        [sb appendFormat:@"  topVC.view: %@ safeArea(b%.0f) hiddenTabBarWhenPushed=%d modalStyle=%ld\n",
         DPFrameIn(topVC.view, key), topVC.view.safeAreaInsets.bottom,
         (int)topVC.hidesBottomBarWhenPushed, (long)topVC.modalPresentationStyle];
    }

    // 底栏（同花顺自绘 tabView + 标准 UITabBar 都看）
    UIViewController *tabVC = THSXFindTabController(rootVC, 0);
    [sb appendFormat:@"\n— 主底栏（tab 控制器）—\n"];
    [sb appendFormat:@"tabVC: %@\n", THSXNameOf(tabVC)];
    UIView *tabView = nil;
    if (tabVC && [tabVC respondsToSelector:NSSelectorFromString(@"tabView")]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        tabView = fn(tabVC, NSSelectorFromString(@"tabView"));
        if (![tabView isKindOfClass:[UIView class]]) tabView = nil;
    }
    BOOL tvOverBottom = NO;
    if (tabView) {
        CGRect r = [tabView convertRect:tabView.bounds toView:key];
        BOOL inWin = (tabView.window == key);
        BOOL visible = inWin && !tabView.hidden && tabView.alpha > 0.05;
        tvOverBottom = visible && r.size.height > 20 && (r.origin.y + r.size.height) >= kh - 40;
        [sb appendFormat:@"tabView: %@ %@ 在window=%d hidden=%d alpha=%.2f 覆盖底部=%d bg=%@\n",
         THSXNameOf(tabView), DPFrameIn(tabView, key), (int)inWin, (int)tabView.hidden,
         tabView.alpha, (int)tvOverBottom, DPColorStr(tabView.backgroundColor)];
        [sb appendFormat:@"  tabView.superview=%@ %@\n", THSXNameOf(tabView.superview),
         DPFrameIn(tabView.superview, key)];
    } else {
        [sb appendString:@"tabView: （取不到）\n"];
    }
    if (tabVC && [tabVC isKindOfClass:[UITabBarController class]]) {
        UITabBar *std = ((UITabBarController *)tabVC).tabBar;
        [sb appendFormat:@"标准 UITabBar: %@ 在window=%d hidden=%d alpha=%.2f bg=%@\n",
         DPFrameIn(std, key), (int)(std.window == key), (int)std.hidden, std.alpha,
         DPColorStr(std.backgroundColor)];
    }

    // 详情页底栏
    [sb appendFormat:@"\n— 详情页底栏 —\n"];
    UIView *cell = order.superview;
    UIView *row = cell.superview;
    [sb appendFormat:@"『下单』按钮: %@ %@ h=%d\n", THSXNameOf(order), DPFrameIn(order, key),
     (int)order.hidden];
    [sb appendFormat:@"  所在格子: %@ %@ h=%d\n", THSXNameOf(cell), DPFrameIn(cell, key),
     (int)cell.hidden];
    [sb appendFormat:@"  所在行  : %@ %@ h=%d 子视图=%lu\n", THSXNameOf(row), DPFrameIn(row, key),
     (int)row.hidden, (unsigned long)row.subviews.count];
    UIView *anc = row.superview;
    NSInteger an = 0;
    while (anc && an++ < 4) {
        [sb appendFormat:@"  行外层[%ld]: %@ %@ h=%d a=%.2f bg=%@ safeArea(b%.0f)\n",
         (long)an, THSXNameOf(anc), DPFrameIn(anc, key), (int)anc.hidden, anc.alpha,
         DPColorStr(anc.backgroundColor), anc.safeAreaInsets.bottom];
        anc = anc.superview;
    }
    if (row) {
        NSInteger ci = 0;
        for (UIView *c in row.subviews) {
            if (ci++ > 8) break;
            [sb appendFormat:@"    行子[%ld] %@ %@ h=%d a=%.2f\n", (long)ci, THSXNameOf(c),
             DPFrameIn(c, key), (int)c.hidden, c.alpha];
        }
    }

    CGRect rowR = row ? [row convertRect:row.bounds toView:key] : CGRectZero;
    CGFloat gap = kh - CGRectGetMaxY(rowR);
    [sb appendFormat:@"底栏行下边缘 y=%.0f  →  距屏幕底 %.0f pt（正常≈ home 安全区 34）\n",
     CGRectGetMaxY(rowR), gap];

    // 可疑点判定
    BOOL gapBig = (row != nil) && gap > 45.0;
    BOOL insetBig = NO;
    NSString *svText = DPScrollReport(key, key, &insetBig);

    NSMutableArray<NSString *> *flagArr = [NSMutableArray array];
    if (tvOverBottom) [flagArr addObject:@"主底栏(tabView)仍可见且压着屏幕底部（透明底栏占着 homebar 位置）"];
    if (gapBig) [flagArr addObject:[NSString stringWithFormat:@"底栏距屏幕底 %.0fpt（>45，被抬高）", gap]];
    if (insetBig) [flagArr addObject:@"某滚动视图 contentInset.bottom 含 83（THSXTab 补的余量落到了详情页）"];
    if (flags) *flags = flagArr.count ? [flagArr componentsJoinedByString:@"；"] : nil;

    [sb appendFormat:@"\n— 命中检测 —\n"];
    [sb appendFormat:@"点在 homebar 中心 (%.0f,%.0f):\n%@\n", kw / 2.0, kh - 8.0,
     DPHitChain(key, CGPointMake(kw / 2.0, kh - 8.0))];
    if (gap > 6) {
        [sb appendFormat:@"点在空白带中心 (%.0f,%.0f):\n%@\n", kw / 2.0, CGRectGetMaxY(rowR) + gap / 2.0,
         DPHitChain(key, CGPointMake(kw / 2.0, CGRectGetMaxY(rowR) + gap / 2.0))];
    }

    [sb appendFormat:@"\n— 底部 130pt 内可见视图（按遍历顺序，最多 48 条）—\n%@", DPBottomViews(key)];

    [sb appendFormat:@"\n— 滚动视图 —\n%@", svText];

    return sb;
}

#pragma mark - 实现

@implementation THSXDetailProbe

+ (NSString *)snapshot {
    UIWindow *key = THSXKeyWindow();
    if (!key) return @"（没有 keyWindow）\n";
    UIButton *order = DPFindButton(key, @"下单", 0);
    if (!order) return @"（当前不在股票详情页：窗口里没找到『下单』按钮）\n";
    return DPBuildReport(key, order, NULL);
}

+ (NSString *)captureNow {
    NSString *text = [self snapshot];
    if (![text hasPrefix:@"（当前不在"]) {
        NSString *dir = [THSXDiag documentsDir];
        [text writeToFile:[dir stringByAppendingPathComponent:@"detail-now.txt"]
               atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
    return text;
}

+ (void)tick {
    UIWindow *key = THSXKeyWindow();
    if (!key) return;
    UIButton *order = DPFindButton(key, @"下单", 0);
    if (!order) { gLastAnomalySig = nil; return; }

    NSString *flags = nil;
    NSString *text = DPBuildReport(key, order, &flags);
    NSString *dir = [THSXDiag documentsDir];
    [text writeToFile:[dir stringByAppendingPathComponent:@"detail-live.txt"]
           atomically:YES encoding:NSUTF8StringEncoding error:NULL];

    if (flags.length) {
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        if (![flags isEqualToString:gLastAnomalySig] || now - gLastAnomalyAt > 5.0) {
            gLastAnomalySig = [flags copy];
            gLastAnomalyAt = now;
            NSDateFormatter *df = [[NSDateFormatter alloc] init];
            df.dateFormat = @"yyyyMMdd-HHmmss";
            NSString *name = [NSString stringWithFormat:@"detail-gap-%@.txt",
                              [df stringFromDate:[NSDate date]]];
            NSString *full = [NSString stringWithFormat:@"【可疑】%@\n%@", flags, text];
            [full writeToFile:[dir stringByAppendingPathComponent:name]
                   atomically:YES encoding:NSUTF8StringEncoding error:NULL];
            [THSXDiag event:@"详情页底部可疑: %@", flags];
        }
    }
}

+ (void)startWatching {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gDetailTimer) return;
            gDetailTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                  dispatch_get_main_queue());
            dispatch_source_set_timer(gDetailTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                                      (uint64_t)(0.8 * NSEC_PER_SEC),
                                      (uint64_t)(0.15 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gDetailTimer, ^{
                @autoreleasepool {
                    [self tick];
                }
            });
            dispatch_resume(gDetailTimer);
        });
    });
}

@end
