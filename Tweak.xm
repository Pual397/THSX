//
//  Tweak.xm
//  同花顺至尊版（cn.com.10jqka.iHexinFee）诊断注入
//  原则：除安全旁路外，hook 里只读 + 记录，不改变 app 行为
//

#import <UIKit/UIKit.h>
#import "THSXDiag.h"
#import "THSXPanel.h"

#pragma mark - App 私有类声明（只为编译期类型，实现都在 App 里）

@interface TabBarControllerEx : UITabBarController
- (NSArray *)getItems;
- (void)updateTabbar;
- (BOOL)hx_customTabBarActive;
@end

@interface AMUITabFm : NSObject
- (NSArray *)createViewControllerForTab;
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

#pragma mark - 小工具

static NSString *THSXTitlesOfViewControllers(NSArray *vcs) {
    NSMutableArray *titles = [NSMutableArray array];
    for (UIViewController *vc in vcs) {
        if (![vc isKindOfClass:[UIViewController class]]) continue;
        NSString *t = vc.tabBarItem.title ?: vc.title;
        if (!t.length && [vc isKindOfClass:[UINavigationController class]]) {
            t = ((UINavigationController *)vc).topViewController.title;
        }
        [titles addObject:[NSString stringWithFormat:@"%@(%@)", THSXNameOf(vc), t ?: @"-"]];
    }
    return [titles componentsJoinedByString:@", "];
}

static NSString *THSXItemTitles(NSArray *items) {
    NSMutableArray *titles = [NSMutableArray array];
    for (UITabBarItem *it in items) {
        if (![it isKindOfClass:[UITabBarItem class]]) continue;
        [titles addObject:[NSString stringWithFormat:@"%@|tag=%ld", it.title ?: @"-", (long)it.tag]];
    }
    return [titles componentsJoinedByString:@", "];
}

#pragma mark - VC / 导航 / 底栏观察

%hook UIViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    THSXLog(@"VC 出现 %@", THSXNameOf(self));
}

- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    THSXLog(@"VC 消失 %@", THSXNameOf(self));
}

%end

%hook UINavigationController

- (void)pushViewController:(UIViewController *)viewController animated:(BOOL)animated {
    %orig;
    THSXLog(@"NAV push -> %@", THSXNameOf(viewController));
}

- (void)setViewControllers:(NSArray *)viewControllers animated:(BOOL)animated {
    %orig;
    THSXLog(@"NAV setViewControllers n=%lu stack=%@",
            (unsigned long)viewControllers.count, THSXTitlesOfViewControllers(viewControllers));
}

%end

%hook UITabBarController

- (void)setViewControllers:(NSArray *)viewControllers {
    %orig;
    THSXLog(@"TBC setViewControllers n=%lu -> %@",
            (unsigned long)viewControllers.count, THSXTitlesOfViewControllers(viewControllers));
}

- (void)setViewControllers:(NSArray *)viewControllers animated:(BOOL)animated {
    %orig;
    THSXLog(@"TBC setViewControllers(animated) n=%lu", (unsigned long)viewControllers.count);
}

- (void)setSelectedIndex:(NSUInteger)selectedIndex {
    %orig;
    THSXLog(@"TBC selectedIndex -> %lu", (unsigned long)selectedIndex);
}

- (void)setSelectedViewController:(UIViewController *)selectedViewController {
    %orig;
    THSXLog(@"TBC selectedVC -> %@", THSXNameOf(selectedViewController));
}

%end

%hook UITabBar

- (void)setItems:(NSArray *)items animated:(BOOL)animated {
    %orig;
    THSXLog(@"UITabBar setItems n=%lu [%@]", (unsigned long)items.count, THSXItemTitles(items));
}

- (void)setSelectedItem:(UITabBarItem *)selectedItem {
    %orig;
    THSXLog(@"UITabBar selected -> %@", selectedItem.title ?: @"-");
}

%end

#pragma mark - 同花顺主底栏（TabBarControllerEx / AMUITabFm）

%hook AMUITabFm

- (NSArray *)createViewControllerForTab {
    NSArray *vcs = %orig;
    THSXLog(@"TAB createViewControllerForTab n=%lu -> %@",
            (unsigned long)vcs.count, THSXTitlesOfViewControllers(vcs));
    return vcs;
}

%end

%hook TabBarControllerEx

- (NSArray *)getItems {
    NSArray *items = %orig;
    THSXLog(@"TAB getItems n=%lu [%@]", (unsigned long)items.count, THSXItemTitles(items));
    return items;
}

- (void)updateTabbar {
    %orig;
    THSXLog(@"TAB updateTabbar custom=%d vcs=%lu [%@]",
            [self hx_customTabBarActive],
            (unsigned long)self.viewControllers.count,
            THSXTitlesOfViewControllers(self.viewControllers));
}

- (void)setSelectedIndex:(NSUInteger)selectedIndex {
    %orig;
    THSXLog(@"TAB select -> %lu (vcs=%lu)", (unsigned long)selectedIndex,
            (unsigned long)self.viewControllers.count);
}

%end

#pragma mark - 安全检测旁路（12.18.00 实测：实例检测与 safeExit 本来就是空实现，
#pragma mark   但登录/交易流程会读 hx_isJailbroken，这里统一给 NO）

%hook HXSecurityInitialize

+ (BOOL)checkAppEnvironment {
    static BOOL logged = NO;
    if (!logged) {
        logged = YES;
        THSXLog(@"SEC checkAppEnvironment -> NO（旁路越狱/注入/调试器检测）");
    }
    return NO;
}

%end

%hook UIDevice

- (BOOL)hx_isJailbroken {
    static BOOL logged = NO;
    if (!logged) {
        logged = YES;
        THSXLog(@"SEC UIDevice hx_isJailbroken -> NO");
    }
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
    THSXLog(@"SEC SecuritySDKManager safeExit 已被拦截");
}

%end

%hook AMSecuritySDKService

- (void)safeExit {
    THSXLog(@"SEC AMSecuritySDKService safeExit 已被拦截");
}

%end

#pragma mark - 窗口 / 启动

%hook UIWindow

- (void)setRootViewController:(UIViewController *)rootViewController {
    %orig;
    THSXLog(@"WINDOW %@ rootVC -> %@", THSXNameOf(self), THSXNameOf(rootViewController));
}

- (void)makeKeyAndVisible {
    %orig;
    THSXLog(@"WINDOW makeKeyAndVisible %@", THSXNameOf(self));
    dispatch_async(dispatch_get_main_queue(), ^{
        [THSXPanel installWhenReady];
    });
}

%end

%ctor {
    @autoreleasepool {
        NSLog(@"[THSX] v%@ loaded", THSX_VERSION);
        [THSXDiag event:@"[THSX] v%@ 已注入 %@", THSX_VERSION, [NSBundle mainBundle].bundleIdentifier];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [THSXPanel installWhenReady];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [THSXPanel installWhenReady];
        });
    }
}
