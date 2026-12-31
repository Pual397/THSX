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
#import "THSXSpeed.h"
#import "THSXGroupDrawer.h"

#pragma mark - App 私有类声明（只为编译期类型）

@interface HXStockDetailBottomMenuViewController : UIViewController
@end

@interface HXStockDetailBottomToolbarsView : UIView
- (id)initWithConfigItems:(NSArray *)items;
- (void)setConfigItems:(NSArray *)items;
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
- (void)hx_layoutCustomTabBar;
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

- (void)updateTabbar {
    %orig;
    [THSXTab onTabControllerLayout:self];
    [THSXTools ensureGestureInstalledOnTabController:self];
    [THSXWeb syncWithCurrentTab];
}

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
    [THSXWeb syncWithCurrentTab];
}

- (void)hx_selectTabAtIndex:(long)index {
    NSUInteger n = self.viewControllers.count;
    if (index < 0 || (n > 0 && (NSUInteger)index >= n)) {
        THSXLog(@"TAB hx_selectTabAtIndex 越界 %ld (vcs=%lu)", index, (unsigned long)n);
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


#pragma mark - 股票详情页底栏（数据源过滤 + 事件驱动均分，零定时器）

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

#pragma mark - 启动

%ctor {
    @autoreleasepool {
        NSLog(@"[THSX] clean %@ loaded", THSX_VERSION);
        dispatch_async(dispatch_get_main_queue(), ^{
            [THSXTab startDefaultTabWatching];
            [THSXTools startWatching];
            [THSXStockBar startWatching];
            [THSXHQ startWatching];
            [THSXWeb startWatching];
        });
    }
}
