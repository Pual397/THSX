//
//  Tweak.xm
//  同花顺至尊版（cn.com.10jqka.iHexinFee）诊断注入
//  原则：除安全旁路外，hook 里只读 + 记录，不改变 app 行为
//

#import <UIKit/UIKit.h>
#import "THSXDiag.h"
#import "THSXPanel.h"
#import "THSXHome.h"
#import "THSXTools.h"
#import "THSXTab.h"
#import "THSXStockBar.h"
#import "THSXHQ.h"
#import "THSXWeb.h"
#import "THSXSpeed.h"
#import "THSXGroupDrawer.h"
#import "THSXDetailProbe.h"

#pragma mark - App 私有类声明（只为编译期类型，实现都在 App 里）

@interface TabBarControllerEx : UITabBarController
- (NSArray *)getItems;
- (void)updateTabbar;
- (BOOL)hx_customTabBarActive;
- (void)hx_selectTabAtIndex:(long)index;
- (void)hx_layoutCustomTabBar;
@end

@interface HXStockDetailBottomMenuViewController : UIViewController
@end

@interface HXStockDetailBottomToolbarsView : UIView
- (id)initWithConfigItems:(NSArray *)items;
- (void)setConfigItems:(NSArray *)items;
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

@interface HXGridAppDataService : NSObject
- (void)setMaxShowCount:(long)count;
- (long)getMaxShowCount;
@end

@interface HXFeedAppCloudCacheManager : NSObject
- (void)setMaxGridCount:(long)count;
- (long)maxGridCount;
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

#pragma mark - 底栏裁剪规则

// 默认只保留这四个；可用 Documents/THSX/keep-tabs.txt 覆盖（每行一个标题，# 开头为注释）
static NSArray<NSString *> *THSXKeepTitles(void) {
    static NSArray<NSString *> *cached = nil;
    static NSTimeInterval cachedAt = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (cached && now - cachedAt < 2.0) return cached;

    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *path = [[THSXDiag documentsDir] stringByAppendingPathComponent:@"keep-tabs.txt"];
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (content.length) {
        for (NSString *line in [content componentsSeparatedByString:@"\n"]) {
            NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!t.length || [t hasPrefix:@"#"]) continue;
            [out addObject:t];
        }
    }
    if (out.count == 0) {
        // 默认只保留三个业务页（首页去掉，工具宫格改由长按底栏呼出）
        [out addObjectsFromArray:@[@"行情", @"自选", @"交易"]];
    }
    cached = [out copy];
    cachedAt = now;
    return cached;
}

static BOOL THSXTitleMatches(NSString *title, NSArray<NSString *> *whitelist) {
    if (!title.length) return NO;
    for (NSString *w in whitelist) {
        if ([title isEqualToString:w]) return YES;
        if ([title containsString:w]) return YES;
    }
    return NO;
}

static NSString *THSXTabTitleOf(UIViewController *vc) {
    NSString *t = vc.tabBarItem.title;
    if (!t.length) t = vc.title;
    if (!t.length && [vc isKindOfClass:[UINavigationController class]]) {
        t = ((UINavigationController *)vc).topViewController.title;
    }
    return t ?: @"";
}

/// 按白名单裁剪 VC 数组；命中太少/没变化就原样返回（兜底，绝不把底栏裁空）
static NSArray *THSXFilterViewControllers(NSArray *vcs, NSString *tag) {
    if (![vcs isKindOfClass:[NSArray class]] || vcs.count == 0) return vcs;
    NSArray<NSString *> *keep = THSXKeepTitles();

    NSMutableArray *kept = [NSMutableArray array];
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (id obj in vcs) {
        if (![obj isKindOfClass:[UIViewController class]]) {
            [kept addObject:obj];
            continue;
        }
        NSString *title = THSXTabTitleOf(obj);
        [titles addObject:[NSString stringWithFormat:@"%@(%@)", THSXNameOf(obj), title]];
        if (THSXTitleMatches(title, keep)) [kept addObject:obj];
    }

    if (kept.count < 2 || kept.count >= vcs.count) {
        THSXLog(@"TAB 裁剪跳过[%@]：原 %lu 个 [%@]，命中 %lu，白名单=%@",
                tag, (unsigned long)vcs.count, [titles componentsJoinedByString:@", "],
                (unsigned long)kept.count, [keep componentsJoinedByString:@"/"]);
        return vcs;
    }

    THSXLog(@"TAB 裁剪[%@]：%lu -> %lu，白名单=%@，原=[%@]",
            tag, (unsigned long)vcs.count, (unsigned long)kept.count,
            [keep componentsJoinedByString:@"/"], [titles componentsJoinedByString:@", "]);
    return [kept copy];
}

/// 按白名单裁剪 UITabBarItem 数组（展示层兜底）
static NSArray *THSXFilterItems(NSArray *items, NSString *tag) {
    if (![items isKindOfClass:[NSArray class]] || items.count == 0) return items;
    NSArray<NSString *> *keep = THSXKeepTitles();

    NSMutableArray *kept = [NSMutableArray array];
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (id obj in items) {
        NSString *title = [obj isKindOfClass:[UITabBarItem class]] ? ((UITabBarItem *)obj).title : @"";
        [titles addObject:title ?: @"-"];
        if (THSXTitleMatches(title ?: @"", keep)) [kept addObject:obj];
    }

    if (kept.count < 2 || kept.count >= items.count) return items;

    THSXLog(@"TAB 裁 item[%@]：%lu -> %lu，原=[%@]", tag,
            (unsigned long)items.count, (unsigned long)kept.count,
            [titles componentsJoinedByString:@", "]);
    return [kept copy];
}

#pragma mark - VC / 导航 / 底栏观察

%hook UIViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    THSXLog(@"VC 出现 %@", THSXNameOf(self));
    [THSXHome handleAppear:self];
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

#pragma mark - 同花顺主底栏（TabBarControllerEx）
// 注意：不裁剪 viewControllers（会打乱 App 内部下标，交易页曾因 objectAtIndex:3 崩溃），
// 只隐藏底栏里不在白名单的格子视图（白名单在 THSXTab 里）。

%hook TabBarControllerEx

- (void)viewDidLoad {
    %orig;
    [THSXTab onTabControllerReady:self];
    [THSXTools ensureGestureInstalledOnTabController:self];
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    [THSXTab onTabControllerReady:self];
    [THSXTools ensureGestureInstalledOnTabController:self];
    [THSXWeb syncWithCurrentTab];
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [THSXTab onTabControllerAppear:self];
    [THSXTools ensureGestureInstalledOnTabController:self];
    [THSXWeb syncWithCurrentTab];
}

- (void)viewDidLayoutSubviews {
    %orig;
    [THSXTab onTabControllerLayout:self];
    [THSXTools ensureGestureInstalledOnTabController:self];
}

- (void)hx_layoutCustomTabBar {
    %orig;
    [THSXTab onTabControllerLayout:self];
    [THSXTools ensureGestureInstalledOnTabController:self];
}

- (void)setSelectedIndex:(NSUInteger)selectedIndex {
    NSUInteger n = self.viewControllers.count;
    if (n == 0) {
        %orig;
        return;
    }
    if (selectedIndex >= n) {
        THSXLog(@"TAB setSelectedIndex 越界 %lu >= %lu，已忽略", (unsigned long)selectedIndex, (unsigned long)n);
        return;
    }

    NSInteger home =  [THSXTab indexOfTabContaining:@"首页" in:self.viewControllers];
    NSInteger pref =  [THSXTab indexOfTabContaining:@"自选" in:self.viewControllers];
    if (home >= 0 && (NSInteger)selectedIndex == home && pref >= 0 && pref != home) {
        THSXLog(@"TAB 首页已隐藏，改切自选（index=%ld）", (long)pref);
        [(UITabBarController *)self setSelectedIndex:(NSUInteger)pref];
        return;
    }

    %orig;
    [THSXTools hide];
    [THSXWeb syncWithCurrentTab];
}

- (void)updateTabbar {
    %orig;
    [THSXTab onTabControllerLayout:self];
    [THSXTools ensureGestureInstalledOnTabController:self];
    [THSXWeb syncWithCurrentTab];
    THSXLog(@"TAB updateTabbar custom=%d vcs=%lu [%@]",
            [self hx_customTabBarActive],
            (unsigned long)self.viewControllers.count,
            THSXTitlesOfViewControllers(self.viewControllers));
}

- (void)hx_selectTabAtIndex:(long)index {
    NSUInteger n = self.viewControllers.count;
    if (index < 0 || (n > 0 && (NSUInteger)index >= n)) {
        THSXLog(@"TAB hx_selectTabAtIndex 越界 %ld (vcs=%lu)，已忽略", index, (unsigned long)n);
        return;
    }
    %orig;
    [THSXWeb syncWithCurrentTab];
}

%end

%hook _TtC20HXHQMarketEssentials19MarketEssentialsDSL

- (id)initWithContext:(id)ctx node:(id)node {
    id obj = %orig;
    if ([obj isKindOfClass:[UIView class]]) {
        [THSXHQ collapseImmediatelyForView:(UIView *)obj];
    }
    return obj;
}

- (void)onDSLPageAppeared {
    %orig;
    [THSXHQ collapseImmediatelyForView:(UIView *)self];
    [THSXWeb setHQActive:YES];
}

- (void)onDSLPageRefreshed:(id)arg {
    %orig;
    [THSXHQ collapseImmediatelyForView:(UIView *)self];
    [THSXWeb setHQActive:YES];
}

%end

%hook WKWebView

- (id)initWithFrame:(CGRect)frame configuration:(id)configuration {
    [THSXWeb installEarlyScriptOnConfig:configuration];
    return %orig;
}

%end

#pragma mark - 左侧分组抽屉（编辑态并列图钉永久置顶 + 浏览态自适应双列）

%hook _TtC11HXWatchList42GroupDrawerStockGroupEditableTableViewCell

- (void)layoutSubviews {
    %orig;
    [THSXGroupDrawer layoutEditableCell:(UITableViewCell *)self];
}

%end

%hook _TtC11HXWatchList25GroupDrawerViewController

- (void)updateAllWatchListGroups:(id)groups {
    id sorted = [THSXGroupDrawer reorderGroupsPayload:groups forDrawerVC:(UIViewController *)self];
    %orig(sorted);
}

- (void)handleEventFromDrawerDidOpenNotification:(id)noti {
    [THSXGroupDrawer invalidateLayoutForDrawerVC:(UIViewController *)self];
    %orig;
}

- (void)quitEditModeAndRemoveAlertView {
    [THSXGroupDrawer invalidateLayoutForDrawerVC:(UIViewController *)self];
    %orig;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    NSInteger origCount = %orig;
    return [THSXGroupDrawer visualRowCountForDrawerVC:(UIViewController *)self
                                            tableView:tableView
                                              section:section
                                            origCount:origCount];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    return [THSXGroupDrawer cellForDrawerVC:(UIViewController *)self
                                  tableView:tableView
                                  indexPath:indexPath
                                  origBlock:^UITableViewCell *(NSIndexPath *origIP) {
        return %orig(tableView, origIP);
    }
                                selectBlock:^(NSIndexPath *origIP) {
        [(id<UITableViewDelegate>)self tableView:tableView didSelectRowAtIndexPath:origIP];
    }];
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return [THSXGroupDrawer heightForDrawerVC:(UIViewController *)self
                                    tableView:tableView
                                    indexPath:indexPath
                                   origHeight:^CGFloat(NSIndexPath *origIP) {
        return %orig(tableView, origIP);
    }];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    BOOL handled = [THSXGroupDrawer handleDidSelectForDrawerVC:(UIViewController *)self
                                                     tableView:tableView
                                                     indexPath:indexPath
                                                   selectBlock:^(NSIndexPath *origIP) {
        %orig(tableView, origIP);
    }];
    if (!handled) {
        %orig;
    }
}

%end

#pragma mark - 首页宫格：解除"只能两栏"的深层限制

// HXGridAppDataService -setMaxShowCount: 只是转发到
// HXFeedAppCloudCacheManager -setMaxGridCount:（ivar _maxGridCount）。
// 真正的截断在 -getMyShowAppArr：_myAppShowArr.count > _maxGridCount 时
// removeObjectsInRange:(maxGridCount, count - maxGridCount)，把尾部应用直接丢掉。
// 所以要把这一层的上限抬起来，否则行数调多大都只有 2 行数据。
%hook HXFeedAppCloudCacheManager

- (void)setMaxGridCount:(long)count {
    if ([THSXHome enabled]) {
        long want = (long)[THSXHome desiredMaxCells];
        if (want > count) {
            THSXLog(@"GRID maxGridCount %ld -> %ld（白名单放行尾部应用）", count, want);
            %orig(want);
            return;
        }
    }
    %orig(count);
}

%end

%hook HXGridAppDataService

- (void)setMaxShowCount:(long)count {
    // 只记录，不在这里改：真正生效的字段是 _maxGridCount（上面那个 hook）
    THSXLog(@"GRID setMaxShowCount %ld", count);
    %orig(count);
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

#pragma mark - 股票详情页底栏（数据源过滤 + 事件驱动均分，零定时器）

@interface HSBottomMenuViewController : UIViewController
@end

@interface HXStockDetailBottomToolViewController : UIViewController
@end

%hook HXStockDetailBottomToolbarsView

- (id)initWithConfigItems:(NSArray *)items {
    return %orig([THSXStockBar filterConfigItems:items]);
}

- (void)setConfigItems:(NSArray *)items {
    %orig([THSXStockBar filterConfigItems:items]);
}

- (void)layoutSubviews {
    %orig;
    [THSXStockBar layoutToolbarView:self];
}

%end

%hook HXStockDetailBottomMenuViewController

- (void)viewDidLayoutSubviews {
    %orig;
    [THSXStockBar applyLayoutInView:self.view];
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [THSXStockBar applyLayoutInView:self.view];
}

%end

%hook HXStockDetailBottomToolViewController

- (void)viewDidLayoutSubviews {
    %orig;
    [THSXStockBar applyLayoutInView:self.view];
}

%end

%hook HSBottomMenuViewController

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    [THSXStockBar applyLayoutInView:self.view];
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    [THSXStockBar applyLayoutInView:self.view];
}

%end

#pragma mark - 宿主提速（跳过开屏/页面广告、拦截隐藏首页预加载、关闭卡顿抓栈与广告埋点）

%hook HXKaiPingAdManager

- (BOOL)needToShowAd {
    if ([THSXSpeed blockAds]) return NO;
    return %orig;
}

- (BOOL)isShowKaiPingAd {
    if ([THSXSpeed blockAds]) return NO;
    return %orig;
}

- (void)showKaiPingAd {
    if ([THSXSpeed blockAds]) return;
    %orig;
}

- (void)checkAD {
    if ([THSXSpeed blockAds]) return;
    %orig;
}

%end

%hook HXAdvertisingManager

- (void)requestAdWhenTradeTabClicked {
    if ([THSXSpeed blockAds]) return;
    %orig;
}

- (void)checkAndDownloadPicImageAtPosition:(id)position {
    if ([THSXSpeed blockAds]) return;
    %orig;
}

- (void)checkAndDownloadPicImageAtPosition:(id)position extend:(id)extend {
    if ([THSXSpeed blockAds]) return;
    %orig;
}

+ (void)sendADLogWithADModel:(id)model actionType:(long long)type {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

+ (void)sendADLogWithADModel:(id)model actionType:(long long)type extDic:(id)ext {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

+ (void)sendADLogWithAdtype:(id)adtype adId:(id)adId actionType:(long long)type {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

+ (void)sendADLogWithAdtype:(id)adtype adId:(id)adId actionType:(long long)type extDic:(id)ext {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

%end

%hook HXHomePageBigImageAdViewController

- (void)loadAdDataWithShouldDownloadPic:(BOOL)download {
    if ([THSXSpeed blockAds]) return;
    %orig;
}

%end

%hook HXAdViewManager

- (BOOL)stockInfoSatisfiedADCondition {
    if ([THSXSpeed blockAds]) return NO;
    return %orig;
}

%end

%hook HXHomePagePreLoadRequest

- (void)getPreLoadData {
    if ([THSXSpeed blockHomePreload]) return;
    %orig;
}

- (void)regetPreLoadData {
    if ([THSXSpeed blockHomePreload]) return;
    %orig;
}

- (BOOL)checkNeedPreLoadHomePageData:(id)arg {
    if ([THSXSpeed blockHomePreload]) return NO;
    return %orig;
}

%end

%hook HXAPMHangMonitor

- (void)startHangMonitor {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

- (void)onStart:(id)arg {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

%end

%hook HXAPMEventMonitor

- (void)onEventModule:(id)module eventId:(id)eventId infoDict:(id)dict {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

- (void)onEventModule:(id)module eventId:(id)eventId anyTypeInfoDict:(id)dict {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

- (void)recordEventWithModuleName:(id)module eventName:(id)name {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

- (void)recordEventWithEventInfo:(id)info {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

%end

%hook SendAdvertisementStat

+ (void)sendADStatWithId:(id)adId andClickType:(id)type {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

+ (void)sendADStatWithId:(id)adId andClickType:(id)type recinfo:(id)rec {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

+ (void)sendADStatWithId:(id)adId andClickType:(id)type clickseat:(id)seat {
    if ([THSXSpeed blockAPM]) return;
    %orig;
}

+ (void)sendADMStatWithId:(id)adId andClickType:(id)type recinfo:(id)rec {
    if ([THSXSpeed blockAPM]) return;
    %orig;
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
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [THSXTab startWatching];
            [THSXStockBar startWatching];
            [THSXHQ startWatching];
            [THSXWeb startWatching];
        });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [THSXHome startWatching];
            [THSXTools startWatching];
            [THSXDetailProbe startWatching];
        });
    }
}
