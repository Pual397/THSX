//
//  THSXHQ.m
//

#import "THSXHQ.h"
#import "THSXDiag.h"
#import <objc/message.h>

static dispatch_source_t gWatchTimer = nil;
static BOOL gDefaultTabApplied = NO;
static NSTimeInterval gStartTime = 0;
static NSInteger gHiddenCards = 0;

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

#pragma mark - 行情页清理

+ (void)cleanView:(UIView *)view {
    if (!view) return;
    NSString *name = THSXNameOf(view);

    // 1) 快捷入口那一排（选股 / 打新日历 / ETF基金 / 同花顺热榜 / 大盘回顾 / 北交所）
    if ([name containsString:@"ShortcutsList"]) {
        UIView *card = THSXAncestorNamed(view, @"CardContainer");
        if (card && !card.hidden) {
            card.hidden = YES;
            gHiddenCards++;
            THSXLog(@"HQ 隐藏快捷入口那一排（class=%@ h=%.0f）", THSXNameOf(card), card.frame.size.height);
        }
    }

    // 2) 晚间复盘卡片：靠标题文本定位，再往上找到卡片容器
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *text = ((UILabel *)view).text;
        if (text.length && [text containsString:@"晚间复盘"]) {
            UIView *card = THSXAncestorNamed(view, @"CardContainer");
            if (card && !card.hidden) {
                card.hidden = YES;
                gHiddenCards++;
                THSXLog(@"HQ 隐藏晚间复盘卡片（class=%@ h=%.0f）", THSXNameOf(card), card.frame.size.height);
            }
        }
    }

    for (UIView *sub in view.subviews) {
        [self cleanView:sub];
    }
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
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                                      (uint64_t)(1.2 * NSEC_PER_SEC),
                                      (uint64_t)(0.3 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gWatchTimer, ^{
                [self applyDefaultTabIfNeeded];
                [self cleanNow];
            });
            dispatch_resume(gWatchTimer);
        });
    });
}

@end
