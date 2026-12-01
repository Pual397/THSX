//
//  Tweak.xm  —— THSX Clean（1.2.9-clean）
//  只包含自定义功能：底栏裁剪 / 默认自选 / 长按行情呼出工具浮窗 / 长按自选进持仓股 / 安全旁路
//  没有任何抓取、诊断、悬浮球、分享功能。
//

#import <UIKit/UIKit.h>
#import "THSXCore.h"
#import "THSXTab.h"
#import "THSXTools.h"

#pragma mark - App 私有类声明（只为编译期类型）

@interface TabBarControllerEx : UITabBarController
- (NSArray *)getItems;
- (void)updateTabbar;
- (BOOL)hx_customTabBarActive;
- (void)hx_selectTabAtIndex:(long)index;
@end

@interface AMUITabFm : NSObject
- (NSArray *)createViewControllerForTab;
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

#pragma mark - 底栏裁剪

%hook AMUITabFm

- (NSArray *)createViewControllerForTab {
    NSArray *vcs = %orig;
    return [THSXTab filterViewControllers:vcs tag:@"createViewControllerForTab"];
}

%end

%hook TabBarControllerEx

- (NSArray *)getItems {
    return [THSXTab filterItems:%orig tag:@"getItems"];
}

- (void)setSelectedIndex:(NSUInteger)selectedIndex {
    NSUInteger n = self.viewControllers.count;
    if (n > 0 && selectedIndex >= n) {
        THSXLog(@"TAB setSelectedIndex 越界 %lu >= %lu，已忽略",
                (unsigned long)selectedIndex, (unsigned long)n);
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

#pragma mark - 启动

%ctor {
    @autoreleasepool {
        NSLog(@"[THSX] clean 1.2.9 loaded");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [THSXTab startDefaultTabWatching];
            [THSXTools startWatching];
        });
    }
}
