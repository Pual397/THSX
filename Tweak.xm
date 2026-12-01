//
//  Tweak.xm
//  同花顺至尊版（cn.com.10jqka.iHexinFee）诊断注入
//  原则：hook 里只读 + 记录，不改变 app 行为
//

#import <UIKit/UIKit.h>
#import "THSXDiag.h"
#import "THSXPanel.h"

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
    THSXLog(@"TBC selectedIndex -> %lu (%@)", (unsigned long)selectedIndex, THSXNameOf(self));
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
