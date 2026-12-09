//
//  Tweak.xm  —— THSX Clean（1.2.9-clean）
//  只包含自定义功能：底栏裁剪 / 默认自选 / 长按行情呼出工具浮窗 / 长按自选进持仓股 / 安全旁路
//  没有任何抓取、诊断、悬浮球、分享功能。
//

#import <UIKit/UIKit.h>
#import "THSXCore.h"
#import "THSXTab.h"
#import "THSXTools.h"
#import "THSXStockBar.h"
#import "THSXHQ.h"
#import "THSXWeb.h"

#pragma mark - App 私有类声明（只为编译期类型）

@interface HXStockDetailBottomMenuViewController : UIViewController
@end

@interface HSBottomMenuViewController : UIViewController
@end

@interface HXStockDetailBottomToolViewController : UIViewController
@end

@interface HXTimeSharingBottomMenuBaseViewController : UIViewController
@end

@interface TabBarControllerEx : UITabBarController
- (void)updateTabbar;
- (BOOL)hx_customTabBarActive;
- (void)hx_selectTabAtIndex:(long)index;
@end

@interface HXFeedAppCloudCacheManager : NSObject
- (void)setMaxGridCount:(long)count;
- (long)maxGridCount;
@end

@interface HXSecurityInitialize : NSObject
+ (BOOL)checkAppEnvironment;
@end

@interface SecuritySDKManager : NSObject
- (void)safeExit;
@end

@interface AMSecuritySDKService : NSObject
- (void)safeExit;
@end

@interface UMSAgent : NSObject
+ (BOOL)isJailbroken;
@end

@interface UIDevice (THSXJailbreak)
- (BOOL)hx_isJailbroken;
@end

#pragma mark - 底栏（只隐藏格子视图，VC 数组保持原样）

%hook TabBarControllerEx

- (void)setSelectedIndex:(NSUInteger)selectedIndex {
    NSUInteger n = self.viewControllers.count;
    if (n == 0) {
        %orig;
        return;
    }
    if (selectedIndex >= n) {
        THSXLog(@"TAB setSelectedIndex 越界 %lu >= %lu，已忽略",
                (unsigned long)selectedIndex, (unsigned long)n);
        return;
    }

    // 首页的格子被隐藏了，App 若还想切到首页，改切到自选
    NSInteger home = [THSXTab indexOfTabContaining:@"首页" in:self.viewControllers];
    NSInteger pref = [THSXTab indexOfTabContaining:@"自选" in:self.viewControllers];
    if (home >= 0 && (NSInteger)selectedIndex == home && pref >= 0 && pref != home) {
        THSXLog(@"TAB 首页已隐藏，改切自选（index=%ld）", (long)pref);
        [(UITabBarController *)self setSelectedIndex:(NSUInteger)pref];
        return;
    }

    %orig;
    [THSXTools hide];
}

- (void)hx_selectTabAtIndex:(long)index {
    NSUInteger n = self.viewControllers.count;
    if (index < 0 || (n > 0 && (NSUInteger)index >= n)) {
        THSXLog(@"TAB hx_selectTabAtIndex 越界 %ld (vcs=%lu)", index, (unsigned long)n);
        return;
    }
    %orig;
}

%end

#pragma mark - 宫格数据上限（行数取决于"我的应用"有多少）

%hook HXFeedAppCloudCacheManager

- (void)setMaxGridCount:(long)count {
    long want = MAX(count, 60L);
    if (want > count) {
        %orig(want);
        return;
    }
    %orig(count);
}

%end

#pragma mark - 安全检测旁路（登录/交易流程会读 hx_isJailbroken）

%hook HXSecurityInitialize

+ (BOOL)checkAppEnvironment {
    return NO;
}

%end

%hook UIDevice

- (BOOL)hx_isJailbroken {
    return NO;
}

%end

%hook UMSAgent

+ (BOOL)isJailbroken {
    return NO;
}

%end

%hook SecuritySDKManager

- (void)safeExit {
}

%end

%hook AMSecuritySDKService

- (void)safeExit {
}

%end


#pragma mark - 股票详情页底栏（隐藏社区 + 均分）

// App 每次布局都会重排底栏格子，所以在它的布局方法之后再写一次
%hook HXStockDetailBottomToolViewController

- (void)viewDidLayoutSubviews {
    %orig;
    [THSXStockBar applyLayout];
}

%end

%hook HSBottomMenuViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    [THSXStockBar applyLayout];
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [THSXStockBar applyLayout];
}

%end

#pragma mark - 启动

%ctor {
    @autoreleasepool {
        NSLog(@"[THSX] clean %@ loaded (build %s)", THSX_VERSION, THSX_BUILD_STAMP);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [THSXTab startDefaultTabWatching];
            [THSXTools startWatching];
            [THSXStockBar startWatching];
            [THSXHQ startWatching];
            [THSXWeb startWatching];
        });
    }
}
