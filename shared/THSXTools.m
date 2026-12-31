//
//  THSXTools.m
//  干净版：只有工具宫格浮窗 + 持仓股跳转，无任何抓取/诊断
//

#import "THSXTools.h"
#import "THSXCore.h"
#import "THSXSpeed.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

#define THSX_SHEET_TAG 0x7B5D0003

static UIWindow *gToolsWindow = nil;
static UIViewController *gSheetHost = nil;
static UIView *gSheetView = nil;
static __weak UIView *gGestureView = nil;
static UIViewController *gWarmHomeVC = nil;

#pragma mark - 前置声明

@interface THSXTools (SheetStyle)
+ (void)applySheetStyleToGridVC:(UIViewController *)vc force:(BOOL)force;
@end

@interface THSXTools ()
+ (void)ensureGestureInstalled;
+ (void)installGridLayoutHook;
+ (void)buildSheetWindow;
+ (UIViewController *)makeGridVC;
+ (BOOL)tryTapHoldingsItem;
+ (UIView *)itemViewAtPoint:(CGPoint)point inView:(UIView *)view from:(UIView *)bar depth:(NSInteger)depth;
+ (NSString *)labelTextIn:(UIView *)view depth:(NSInteger)depth;
+ (NSString *)titleOfTabItemView:(UIView *)view;
@end

#pragma mark - 小工具

static UICollectionView *THSXFirstCollectionView(UIView *root, NSInteger depth) {
    if (!root || depth > 20) return nil;
    if ([root isKindOfClass:[UICollectionView class]]) return (UICollectionView *)root;
    for (UIView *sub in root.subviews) {
        UICollectionView *r = THSXFirstCollectionView(sub, depth + 1);
        if (r) return r;
    }
    return nil;
}

static NSInteger THSXItemCount(UICollectionView *grid) {
    id ds = grid.dataSource;
    SEL sel = @selector(collectionView:numberOfItemsInSection:);
    if (ds && [ds respondsToSelector:sel]) {
        NSInteger (*fn)(id, SEL, UICollectionView *, NSInteger) =
            (NSInteger (*)(id, SEL, UICollectionView *, NSInteger))objc_msgSend;
        return fn(ds, sel, grid, 0);
    }
    return -1;
}

static id THSXCacheManager(void) {
    Class cls = NSClassFromString(@"HXFeedAppCloudCacheManager");
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(@"sharedInstance");
    if (![cls respondsToSelector:sel]) return nil;
    id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return fn((id)cls, sel);
}

#pragma mark - 数据预热

/// 让 App 自己的配置加载器读本地配置（appIdInfoDic / confAllAppInfoArray 只在这里构建）
static void THSXLoadLocalProfile(void) {
    Class cls = NSClassFromString(@"HXFeedAppManagerDataService");
    if (!cls) return;
    SEL selLoad = NSSelectorFromString(@"loadProfile");
    if (![cls respondsToSelector:selLoad]) return;
    void (*fn)(id, SEL) = (void (*)(id, SEL))objc_msgSend;
    fn((id)cls, selLoad);
}

static BOOL THSXGridCacheHasData(void) {
    id mgr = THSXCacheManager();
    if (!mgr) return NO;
    SEL selEmpty = NSSelectorFromString(@"isDataEmpty");
    if ([mgr respondsToSelector:selEmpty]) {
        BOOL (*fn)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
        if (fn(mgr, selEmpty)) return NO;
    }
    SEL selShow = NSSelectorFromString(@"getMyShowAppArr");
    if ([mgr respondsToSelector:selShow]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        id arr = fn(mgr, selShow);
        if ([arr isKindOfClass:[NSArray class]] && [(NSArray *)arr count] > 0) return YES;
    }
    @try {
        id arr = [mgr valueForKey:@"myAppArr"];
        if ([arr isKindOfClass:[NSArray class]] && [(NSArray *)arr count] > 0) return YES;
    } @catch (NSException *e) {}
    return NO;
}

/// 纯数据层预热：只读本地配置与云端宫格列表，不实例化首页 VC（启动期零首页渲染）
static void THSXWarmUpGridDataLight(void) {
    static BOOL lightWarmed = NO;
    if (lightWarmed) return;
    lightWarmed = YES;

    THSXLoadLocalProfile();

    Class cacheCls = NSClassFromString(@"HXFeedAppCloudCacheManager");
    if (cacheCls) {
        SEL selUpd = NSSelectorFromString(@"updateLocalFileIfNeeded");
        if ([cacheCls respondsToSelector:selUpd]) {
            ((void (*)(id, SEL))objc_msgSend)((id)cacheCls, selUpd);
        }
        id mgr = THSXCacheManager();
        SEL selCheck = NSSelectorFromString(@"checkMyAppState");
        if (mgr && [mgr respondsToSelector:selCheck]) {
            ((void (*)(id, SEL))objc_msgSend)(mgr, selCheck);
        }
    }

    Class storeCls = NSClassFromString(@"HXFeedAppCloudStoreService");
    if (storeCls) {
        SEL selShared = NSSelectorFromString(@"shareInstance");
        if ([storeCls respondsToSelector:selShared]) {
            id store = ((id (*)(id, SEL))objc_msgSend)((id)storeCls, selShared);
            if (store) {
                SEL selDef = NSSelectorFromString(@"loadDefaultConfig");
                if ([store respondsToSelector:selDef]) {
                    ((void (*)(id, SEL))objc_msgSend)(store, selDef);
                }
                SEL selDl = NSSelectorFromString(@"downloadMyAppIds");
                if ([store respondsToSelector:selDl]) {
                    ((void (*)(id, SEL))objc_msgSend)(store, selDl);
                }
            }
        }
    }
    THSXLog(@"宫格纯数据预热完成（hasData=%d）", THSXGridCacheHasData() ? 1 : 0);
}

/// 仅在用户真正长按「行情」且纯数据预热仍为空时，按需触发一次首页 VC 兜底
static void THSXWarmUpHomeVCFallbackIfNeeded(void) {
    THSXWarmUpGridDataLight();
    if (THSXGridCacheHasData()) return;

    static BOOL vcWarmed = NO;
    if (vcWarmed) return;
    vcWarmed = YES;

    Class cls = NSClassFromString(@"_TtC13HXAMFrontPage38HXHomePageRegisteredUserViewController");
    if (!cls) return;
    id (*allocFn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id obj = allocFn((id)cls, @selector(alloc));
    SEL selInit = @selector(init);
    if (![obj respondsToSelector:selInit]) return;
    UIViewController *vc = ((id (*)(id, SEL))objc_msgSend)(obj, selInit);
    if (!vc) return;

    vc.view.frame = [UIScreen mainScreen].bounds;
    [vc.view layoutIfNeeded];
    if ([vc respondsToSelector:@selector(viewWillAppear:)]) [vc viewWillAppear:NO];
    if ([vc respondsToSelector:@selector(viewDidAppear:)]) [vc viewDidAppear:NO];
    gWarmHomeVC = vc;

    __weak UIViewController *weakVC = vc;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(15 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (gWarmHomeVC == weakVC) {
            gWarmHomeVC = nil;
            THSXLog(@"按需兜底首页 VC 已释放");
        }
    });
    THSXLog(@"宫格缓存为空，已按需触发首页 VC 兜底");
}

#pragma mark - 主题（按页面最大不透明背景的亮度判断）

static CGFloat THSXBrightnessOf(UIColor *color) {
    if (![color isKindOfClass:[UIColor class]]) return -1;
    CGFloat r = 0, g = 0, b = 0, a = 0, w = 0;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        if (a < 0.8) return -1;
        return 0.299 * r + 0.587 * g + 0.114 * b;
    }
    if ([color getWhite:&w alpha:&a]) {
        if (a < 0.8) return -1;
        return w;
    }
    return -1;
}

static void THSXScanBackground(UIView *view, CGFloat *bestArea, CGFloat *bestBrightness, NSInteger depth) {
    if (!view || depth > 12) return;
    if (view.hidden || view.alpha < 0.2) return;
    CGFloat b = THSXBrightnessOf(view.backgroundColor);
    if (b >= 0) {
        CGFloat area = view.bounds.size.width * view.bounds.size.height;
        if (area > *bestArea) {
            *bestArea = area;
            *bestBrightness = b;
        }
    }
    for (UIView *sub in view.subviews) {
        THSXScanBackground(sub, bestArea, bestBrightness, depth + 1);
    }
}

static BOOL THSXSheetIsDark(void) {
    static BOOL cached = YES;
    static NSTimeInterval cachedAt = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - cachedAt < 1.0) return cached;

    BOOL dark = YES;
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    NSString *path = [[doc stringByAppendingPathComponent:@"THSX"] stringByAppendingPathComponent:@"theme.txt"];
    NSString *mode = [[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL]
                      stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].lowercaseString;
    if ([mode isEqualToString:@"light"]) {
        dark = NO;
    } else if ([mode isEqualToString:@"dark"]) {
        dark = YES;
    } else {
        UIWindow *win = THSXKeyWindow();
        CGFloat area = 0, brightness = -1;
        if (win) THSXScanBackground(win.rootViewController.view, &area, &brightness, 0);
        if (brightness >= 0) {
            dark = (brightness < 0.5);
            THSXLog(@"主题：最大背景亮度=%.2f -> %@", brightness, dark ? @"夜间" : @"日间");
        }
    }
    cached = dark;
    cachedAt = now;
    return dark;
}

static UIColor *THSXSheetCardColor(void) {
    return THSXSheetIsDark() ? [UIColor colorWithRed:0.08 green:0.08 blue:0.09 alpha:0.99]
                             : [UIColor colorWithWhite:0.97 alpha:0.99];
}

static UIColor *THSXSheetBorderColor(void) {
    return THSXSheetIsDark() ? [UIColor colorWithWhite:1 alpha:0.10] : [UIColor colorWithWhite:0 alpha:0.10];
}

static UIColor *THSXSheetHandleColor(void) {
    return THSXSheetIsDark() ? [UIColor colorWithWhite:1 alpha:0.28] : [UIColor colorWithWhite:0 alpha:0.22];
}

static UIColor *THSXSheetDimColor(void) {
    // 默认不要遮罩；Documents/THSX/dim.txt 写 0~1 可自定义浓度
    static CGFloat alpha = -1;
    static NSTimeInterval cachedAt = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (alpha >= 0 && now - cachedAt < 2.0) return [UIColor colorWithWhite:0 alpha:alpha];

    CGFloat v = 0.0;
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    NSString *path = [[doc stringByAppendingPathComponent:@"THSX"] stringByAppendingPathComponent:@"dim.txt"];
    NSString *cfg = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (cfg.length) {
        CGFloat x = [[cfg stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] floatValue];
        if (x >= 0 && x <= 0.9) v = x;
    }
    alpha = v;
    cachedAt = now;
    return [UIColor colorWithWhite:0 alpha:alpha];
}

#pragma mark - 浮窗宿主

@interface THSXSheetHostVC : UIViewController <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIViewController *gridVC;
@property (nonatomic, strong) UIView *dimView;
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UIView *tabCatcher;
@property (nonatomic, assign) BOOL closing;
@end

@implementation THSXSheetHostVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    self.dimView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.dimView.backgroundColor = THSXSheetDimColor();
    self.dimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UITapGestureRecognizer *dimTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)];
    [self.dimView addGestureRecognizer:dimTap];
    [self.view addSubview:self.dimView];

    // 底栏条：透明点击层，点一下就关浮窗（不变暗、不遮挡）
    self.tabCatcher = [[UIView alloc] initWithFrame:CGRectZero];
    self.tabCatcher.backgroundColor = [UIColor clearColor];
    UITapGestureRecognizer *tabTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)];
    [self.tabCatcher addGestureRecognizer:tabTap];
    [self.view addSubview:self.tabCatcher];

    self.card = [[UIView alloc] initWithFrame:CGRectZero];
    self.card.backgroundColor = THSXSheetCardColor();
    self.card.layer.cornerRadius = 18;
    self.card.layer.borderWidth = 1;
    self.card.layer.borderColor = THSXSheetBorderColor().CGColor;
    self.card.clipsToBounds = YES;
    [self.view addSubview:self.card];

    UIView *handle = [[UIView alloc] initWithFrame:CGRectMake(0, 8, 40, 4)];
    handle.backgroundColor = THSXSheetHandleColor();
    handle.layer.cornerRadius = 2;
    handle.tag = 0x7B5D0004;
    [self.card addSubview:handle];

    if (self.gridVC) {
        [self addChildViewController:self.gridVC];
        self.gridVC.view.backgroundColor = [UIColor clearColor];
        [self.card addSubview:self.gridVC.view];
        [self.gridVC didMoveToParentViewController:self];
    }

    UITapGestureRecognizer *gridTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onGridTap)];
    gridTap.cancelsTouchesInView = NO;
    gridTap.delaysTouchesEnded = NO;
    gridTap.delegate = self;
    [self.card addGestureRecognizer:gridTap];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    return [touch.view isDescendantOfView:self.gridVC.view];
}

- (void)onGridTap {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [THSXTools hide];
    });
}

- (void)dismiss {
    [THSXTools hide];
}

- (void)traitCollectionDidChange:(UITraitCollection *)previous {
    [super traitCollectionDidChange:previous];
    if (@available(iOS 13.0, *)) {
        if (previous && previous.userInterfaceStyle == self.traitCollection.userInterfaceStyle) return;
    }
    self.dimView.backgroundColor = THSXSheetDimColor();
    self.card.backgroundColor = THSXSheetCardColor();
    self.card.layer.borderColor = THSXSheetBorderColor().CGColor;
    UIView *handle = [self.card viewWithTag:0x7B5D0004];
    handle.backgroundColor = THSXSheetHandleColor();
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    if (self.closing) return;
    [self layoutCard];
}

- (NSInteger)gridItemCount {
    UICollectionView *cv = THSXFirstCollectionView(self.gridVC.view, 0);
    return cv ? THSXItemCount(cv) : -1;
}

- (void)layoutCard {
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;
    CGFloat cardW = W - 16;

    CGFloat tabH = [THSXTools tabBarHeight];
    if (tabH <= 0) tabH = 83;

    self.dimView.frame = CGRectMake(0, 0, W, H - tabH);
    self.tabCatcher.frame = CGRectMake(0, H - tabH, W, tabH);
    [self.view bringSubviewToFront:self.tabCatcher];

    CGFloat maxCardH = H - tabH - 16 - 56;

    NSInteger cols = 4;
    CGFloat rowH = 88;
    NSInteger items = [self gridItemCount];
    NSInteger rows = items > 0 ? (items + cols - 1) / cols : 3;
    if (rows < 2) rows = 2;
    NSInteger maxRows = (NSInteger)((maxCardH - 40) / rowH);
    if (maxRows < 2) maxRows = 2;
    if (rows > maxRows) rows = maxRows;

    CGFloat cardH = rows * rowH + 40;
    CGFloat cardY = H - tabH - 8 - cardH;
    self.card.frame = CGRectMake(8, cardY, cardW, cardH);

    UIView *handle = [self.card viewWithTag:0x7B5D0004];
    handle.center = CGPointMake(cardW / 2, 10);

    if (self.gridVC && self.gridVC.isViewLoaded) {
        self.gridVC.view.frame = CGRectMake(8, 24, cardW - 16, rows * rowH + 8);
    }
    [THSXTools applySheetStyleToGridVC:self.gridVC force:YES];
}

@end

#pragma mark - THSXTools

@implementation THSXTools

+ (void)startWatching {
    if (THSXDisabled()) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            [self installGridLayoutHook];
            [self ensureGestureInstalled];
        });
        // 延迟到首屏稳定后做一次纯数据层预热（不建首页 VC、不占冷启动主线程）
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            THSXWarmUpGridDataLight();
        });
    });
}

#pragma mark 底栏长按

+ (UIView *)itemViewAtPoint:(CGPoint)point inView:(UIView *)view from:(UIView *)bar depth:(NSInteger)depth {
    if (!view || depth > 8) return nil;
    NSString *name = NSStringFromClass([view class]);
    if ([name containsString:@"TabBarItemView"] || [name containsString:@"CustomTabBarItemView"]) {
        CGPoint local = [view convertPoint:point fromView:bar];
        if (CGRectContainsPoint(view.bounds, local)) return view;
    }
    for (UIView *sub in view.subviews) {
        UIView *r = [self itemViewAtPoint:point inView:sub from:bar depth:depth + 1];
        if (r) return r;
    }
    return nil;
}

+ (NSString *)labelTextIn:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 4) return nil;
    if ([view isKindOfClass:[UILabel class]] && ((UILabel *)view).text.length) {
        return ((UILabel *)view).text;
    }
    for (UIView *sub in view.subviews) {
        NSString *t = [self labelTextIn:sub depth:depth + 1];
        if (t.length) return t;
    }
    return nil;
}

+ (NSString *)titleOfTabItemView:(UIView *)view {
    NSString *t = [self labelTextIn:view depth:0];
    if (t.length) return t;
    id item = [view valueForKey:@"item"];
    SEL sel = NSSelectorFromString(@"title");
    if (item && [item respondsToSelector:sel]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        id v = fn(item, sel);
        if ([v isKindOfClass:[NSString class]]) return v;
    }
    return nil;
}

+ (void)ensureGestureInstalledOnTabController:(UIViewController *)tabVC {
    if (THSXDisabled() || !tabVC) return;
    UIView *bar = nil;
    SEL sel = NSSelectorFromString(@"tabView");
    if ([tabVC respondsToSelector:sel]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        bar = fn(tabVC, sel);
    }
    if (![bar isKindOfClass:[UIView class]] || bar.bounds.size.height < 20) bar = tabVC.view;
    if (!bar || gGestureView == bar) return;

    UILongPressGestureRecognizer *lp =
        [[UILongPressGestureRecognizer alloc] initWithTarget:[THSXTools shared]
                                                      action:@selector(onLongPress:)];
    lp.minimumPressDuration = 0.4;
    lp.cancelsTouchesInView = NO;
    [bar addGestureRecognizer:lp];
    gGestureView = bar;
    THSXLog(@"长按手势已装在 %@", THSXNameOf(bar));
}

+ (void)ensureGestureInstalled {
    UIWindow *key = THSXKeyWindow();
    if (!key) return;
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
    [self ensureGestureInstalledOnTabController:tabVC];
}

+ (instancetype)shared {
    static THSXTools *instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[THSXTools alloc] init]; });
    return instance;
}

- (void)onLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    UIView *bar = g.view;
    if (!bar) return;
    CGPoint p = [g locationInView:bar];
    UIView *itemView = [THSXTools itemViewAtPoint:p inView:bar from:bar depth:0];
    NSString *title = itemView ? [THSXTools titleOfTabItemView:itemView] : nil;
    if ([title containsString:@"行情"]) {
        [THSXTools show];
        return;
    }
    if ([title containsString:@"自选"]) {
        [THSXTools toggleHoldingsOrZiXuanGu];
        return;
    }
}

+ (CGFloat)tabBarHeight {
    UIWindow *key = THSXKeyWindow();
    if (!key) return 0;
    UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
    if (!tabVC) return 0;
    SEL sel = NSSelectorFromString(@"tabView");
    if ([tabVC respondsToSelector:sel]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        UIView *bar = fn(tabVC, sel);
        if ([bar isKindOfClass:[UIView class]] && bar.bounds.size.height > 20) {
            return bar.bounds.size.height;
        }
    }
    return 0;
}

#pragma mark 工具浮窗

+ (UIViewController *)makeGridVC {
    Class cls = NSClassFromString(@"_TtC6HXGrid28HXHomePageGridViewController");
    if (!cls) return nil;
    id (*allocFn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id obj = allocFn((id)cls, @selector(alloc));
    SEL sel = NSSelectorFromString(@"initWithUserType:");
    if (![obj respondsToSelector:sel]) return nil;
    id (*initFn)(id, SEL, unsigned long) = (id (*)(id, SEL, unsigned long))objc_msgSend;
    return initFn(obj, sel, 1);   // 1 = 已登录用户
}

+ (void)show {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gToolsWindow) return;
        [self buildSheetWindow];
    });
}

+ (void)buildSheetWindow {
    if (gToolsWindow) return;
    [self installGridLayoutHook];
    THSXWarmUpHomeVCFallbackIfNeeded();

    UIWindow *key = THSXKeyWindow();
    if (!key) return;

    CGRect screen = [UIScreen mainScreen].bounds;
    UIWindow *win = nil;
    if (@available(iOS 13.0, *)) {
        if (key.windowScene) win = [[UIWindow alloc] initWithWindowScene:key.windowScene];
    }
    if (!win) win = [[UIWindow alloc] initWithFrame:screen];
    win.frame = screen;
    win.windowLevel = UIWindowLevelAlert + 5;
    win.backgroundColor = [UIColor clearColor];
    win.tag = THSX_SHEET_TAG;
    // 跟随 App 当前外观（同花顺日间/夜间会改 overrideUserInterfaceStyle）
    win.overrideUserInterfaceStyle = key.overrideUserInterfaceStyle;

    THSXSheetHostVC *host = [[THSXSheetHostVC alloc] init];
    host.gridVC = [self makeGridVC];
    win.rootViewController = host;
    win.hidden = NO;

    gToolsWindow = win;
    gSheetHost = host;
    (void)host.view;
    gSheetView = host.card;

    CGRect target = host.card.frame;
    CGRect start = target;
    start.origin.y = screen.size.height;
    host.card.frame = start;
    host.dimView.alpha = 0;
    [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        host.card.frame = target;
        host.dimView.alpha = 1;
    } completion:nil];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [host layoutCard];
    });
}

+ (void)hide {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gToolsWindow || !gSheetView) return;
        THSXSheetHostVC *host = [gSheetHost isKindOfClass:[THSXSheetHostVC class]]
            ? (THSXSheetHostVC *)gSheetHost : nil;
        host.closing = YES;

        UIView *sheet = gSheetView;
        UIView *dim = host.dimView;
        CGRect r = sheet.frame;
        r.origin.y = [UIScreen mainScreen].bounds.size.height;
        [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
            sheet.frame = r;
            dim.alpha = 0;
        } completion:^(BOOL finished) {
            [gToolsWindow setHidden:YES];
            gToolsWindow = nil;
            gSheetHost = nil;
            gSheetView = nil;
        }];
    });
}

#pragma mark 持仓股

static UILabel *THSXFindLabelWithText(UIView *root, NSString *text, NSInteger depth) {
    if (!root || depth > 30) return nil;
    if ([root isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)root).text;
        if (t.length && [t containsString:text]) return (UILabel *)root;
    }
    for (UIView *sub in root.subviews) {
        UILabel *r = THSXFindLabelWithText(sub, text, depth + 1);
        if (r) return r;
    }
    return nil;
}

static UIButton *THSXFindButtonIn(UIView *root, NSInteger depth) {
    if (!root || depth > 6) return nil;
    if ([root isKindOfClass:[UIButton class]]) return (UIButton *)root;
    for (UIView *sub in root.subviews) {
        UIButton *r = THSXFindButtonIn(sub, depth + 1);
        if (r) return r;
    }
    return nil;
}

+ (BOOL)tryTapHoldingsItem {
    UIWindow *key = THSXKeyWindow();
    if (!key) return NO;
    UILabel *label = THSXFindLabelWithText(key, @"持仓股", 0);
    if (!label) return NO;

    UIView *item = label;
    NSInteger guard = 0;
    while (item && guard++ < 8) {
        NSString *name = THSXNameOf(item);
        if ([name containsString:@"ItemView"] || [name containsString:@"Cell"]) break;
        item = item.superview;
    }
    UIButton *btn = THSXFindButtonIn(item ?: label, 0);
    if (!btn) {
        UIView *p = label.superview;
        NSInteger g2 = 0;
        while (p && g2++ < 6) {
            if ([p isKindOfClass:[UIControl class]]) {
                [(UIControl *)p sendActionsForControlEvents:UIControlEventTouchUpInside];
                THSXLog(@"点击持仓股（control=%@）", THSXNameOf(p));
                return YES;
            }
            p = p.superview;
        }
        return NO;
    }
    [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
    THSXLog(@"已点击持仓股（btn=%@ item=%@）", THSXNameOf(btn), THSXNameOf(item));
    return YES;
}

static UILabel *THSXFindExactTopLabel(UIView *root, NSString *text, UIWindow *win, NSInteger depth) {
    if (!root || root.hidden || root.alpha < 0.05 || depth > 28) return nil;
    if ([root isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)root).text;
        if (t.length && [t isEqualToString:text]) {
            CGRect r = [root convertRect:root.bounds toView:win];
            if (r.size.width > 10 && r.size.height > 8 && r.origin.y >= 20 && r.origin.y < 240) {
                return (UILabel *)root;
            }
        }
    }
    for (UIView *sub in root.subviews) {
        UILabel *r = THSXFindExactTopLabel(sub, text, win, depth + 1);
        if (r) return r;
    }
    return nil;
}

+ (BOOL)tryTapTopSubTab:(NSString *)title {
    UIWindow *key = THSXKeyWindow();
    if (!key) return NO;
    UILabel *label = THSXFindExactTopLabel(key, title, key, 0);
    if (!label) return NO;

    UIView *item = label;
    NSInteger guard = 0;
    while (item && guard++ < 8) {
        NSString *name = NSStringFromClass([item class]);
        if ([name containsString:@"ItemView"] || [name containsString:@"Cell"]) break;
        item = item.superview;
    }
    UIButton *btn = THSXFindButtonIn(item ?: label, 0);
    if (btn) {
        [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
        THSXLog(@"已点击顶部子标签「%@」（btn=%@）", title, NSStringFromClass([btn class]));
        return YES;
    }
    UIView *p = label;
    NSInteger g2 = 0;
    while (p && g2++ < 8) {
        if ([p isKindOfClass:[UIControl class]]) {
            [(UIControl *)p sendActionsForControlEvents:UIControlEventTouchUpInside];
            THSXLog(@"已点击顶部子标签「%@」（control=%@）", title, NSStringFromClass([p class]));
            return YES;
        }
        p = p.superview;
    }
    // 部分自选子标签是 UICollectionViewCell，走 collectionView didSelectItemAtIndexPath
    UIView *cell = label;
    NSInteger g3 = 0;
    while (cell && g3++ < 8) {
        if ([cell isKindOfClass:[UICollectionViewCell class]]) {
            UIView *cv = cell.superview;
            while (cv && ![cv isKindOfClass:[UICollectionView class]]) cv = cv.superview;
            if ([cv isKindOfClass:[UICollectionView class]]) {
                UICollectionView *coll = (UICollectionView *)cv;
                NSIndexPath *ip = [coll indexPathForCell:(UICollectionViewCell *)cell];
                if (ip && [coll.delegate respondsToSelector:@selector(collectionView:didSelectItemAtIndexPath:)]) {
                    [coll selectItemAtIndexPath:ip animated:NO scrollPosition:UICollectionViewScrollPositionNone];
                    [coll.delegate collectionView:coll didSelectItemAtIndexPath:ip];
                    THSXLog(@"已选中顶部子标签「%@」（collectionView=%@）", title, NSStringFromClass([coll class]));
                    return YES;
                }
            }
            break;
        }
        cell = cell.superview;
    }
    return NO;
}

static BOOL gInHoldingsPage = NO;

static BOOL THSXLabelLooksSelected(UILabel *label) {
    if (!label) return NO;
    UIView *p = label;
    NSInteger g = 0;
    while (p && g++ < 6) {
        if ([p isKindOfClass:[UIControl class]] && ((UIControl *)p).isSelected) return YES;
        if ([p isKindOfClass:[UICollectionViewCell class]] && ((UICollectionViewCell *)p).isSelected) return YES;
        p = p.superview;
    }
    return NO;
}

static BOOL THSXIsCurrentlyInHoldings(void) {
    UIWindow *key = THSXKeyWindow();
    if (!key) return gInHoldingsPage;
    // 1) 优先看顶部「持仓股」vs「自选股」选中态 / 字号
    UILabel *hLabel = THSXFindExactTopLabel(key, @"持仓股", key, 0);
    UILabel *zLabel = THSXFindExactTopLabel(key, @"自选股", key, 0);
    if (hLabel && zLabel) {
        BOOL hSel = THSXLabelLooksSelected(hLabel);
        BOOL zSel = THSXLabelLooksSelected(zLabel);
        if (hSel != zSel) return hSel;
        CGFloat hf = hLabel.font.pointSize, zf = zLabel.font.pointSize;
        if (fabs(hf - zf) > 0.5) return hf > zf;
    }
    // 2) 看页面内是否出现持仓页特征文案
    if (THSXFindLabelWithText(key, @"持仓盈亏", 0) ||
        THSXFindLabelWithText(key, @"当日盈亏", 0) ||
        THSXFindLabelWithText(key, @"总资产", 0)) {
        return YES;
    }
    return gInHoldingsPage;
}

+ (void)toggleHoldingsOrZiXuanGu {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *key = THSXKeyWindow();
        if (!key) return;

        BOOL onZiXuanTab = NO;
        UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
        if ([tabVC isKindOfClass:[UITabBarController class]]) {
            UITabBarController *tc = (UITabBarController *)tabVC;
            NSArray<UIViewController *> *vcs = tc.viewControllers;
            for (NSUInteger i = 0; i < vcs.count; i++) {
                NSString *title = vcs[i].tabBarItem.title ?: vcs[i].title;
                if ([title isKindOfClass:[NSString class]] && [title containsString:@"自选"]) {
                    onZiXuanTab = (tc.selectedIndex == i);
                    if (!onZiXuanTab) [tc setSelectedIndex:i];
                    break;
                }
            }
        }

        if (onZiXuanTab && THSXIsCurrentlyInHoldings()) {
            // 当前已在「持仓股」→ 跳回「自选股」
            if ([self tryTapTopSubTab:@"自选股"]) {
                gInHoldingsPage = NO;
                return;
            }
            __block BOOL done = NO;
            for (NSNumber *d in @[@0.2, @0.5, @0.9]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    if (done) return;
                    if ([self tryTapTopSubTab:@"自选股"]) {
                        done = YES;
                        gInHoldingsPage = NO;
                    }
                });
            }
        } else {
            // 不在「持仓股」→ 跳转到「持仓股」
            if (onZiXuanTab && ([self tryTapHoldingsItem] || [self tryTapTopSubTab:@"持仓股"])) {
                gInHoldingsPage = YES;
                return;
            }
            __block BOOL done = NO;
            for (NSNumber *d in @[@0.25, @0.6, @1.1, @1.8]) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    if (done) return;
                    if ([self tryTapHoldingsItem] || [self tryTapTopSubTab:@"持仓股"]) {
                        done = YES;
                        gInHoldingsPage = YES;
                    }
                });
            }
        }
    });
}

+ (void)jumpToHoldingsOnLaunch {
    static BOOL launched = NO;
    if (launched || THSXDisabled()) return;
    launched = YES;

    __block BOOL done = NO;
    NSArray<NSNumber *> *delays = @[@0.35, @0.8, @1.4, @2.2];
    for (NSNumber *d in delays) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (done) return;
            if ([self tryTapHoldingsItem] || [self tryTapTopSubTab:@"持仓股"]) {
                done = YES;
                gInHoldingsPage = YES;
            }
        });
    }
}

+ (void)triggerBackgroundTradeAutoLogin {
    static BOOL triggered = NO;
    if (triggered || THSXDisabled() || ![THSXSpeed autoLoginTrade]) return;
    triggered = YES;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        if (THSXDisabled() || ![THSXSpeed autoLoginTrade]) return;
        Class wtCls = NSClassFromString(@"WtLoginUtil");
        if (!wtCls) return;
        @try {
            SEL canSel = NSSelectorFromString(@"canProcessAutoWtLogin");
            BOOL can = NO;
            if ([wtCls respondsToSelector:canSel]) {
                BOOL (*canFn)(id, SEL) = (BOOL (*)(id, SEL))objc_msgSend;
                can = canFn((id)wtCls, canSel);
            }
            if (!can) {
                THSXLog(@"TRADE 后台自动登录：canProcessAutoWtLogin=NO，跳过");
                return;
            }
            SEL procSel = NSSelectorFromString(@"processAutoWtLogin:loginBehaviorObj:isAfterWtRequest:");
            if ([wtCls respondsToSelector:procSel]) {
                void (*procFn)(id, SEL, BOOL, id, BOOL) = (void (*)(id, SEL, BOOL, id, BOOL))objc_msgSend;
                procFn((id)wtCls, procSel, NO, nil, NO);
                THSXLog(@"TRADE 已触发后台交易账户静默自动登录");
            }
        } @catch (NSException *e) {
            THSXLog(@"TRADE 后台自动登录异常：%@", e.reason);
        }
    });
}

+ (void)jumpToHoldings {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *key = THSXKeyWindow();
        if (!key) return;

        UIViewController *tabVC = THSXFindTabController(key.rootViewController, 0);
        if ([tabVC isKindOfClass:[UITabBarController class]]) {
            UITabBarController *tc = (UITabBarController *)tabVC;
            NSArray<UIViewController *> *vcs = tc.viewControllers;
            for (NSUInteger i = 0; i < vcs.count; i++) {
                NSString *title = vcs[i].tabBarItem.title ?: vcs[i].title;
                if ([title isKindOfClass:[NSString class]] && [title containsString:@"自选"]) {
                    if (tc.selectedIndex != i) [tc setSelectedIndex:i];
                    break;
                }
            }
        }

        __block BOOL done = NO;
        NSArray<NSNumber *> *delays = @[@0.25, @0.6, @1.1, @1.8];
        for (NSNumber *d in delays) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if (done) return;
                if ([self tryTapHoldingsItem]) done = YES;
            });
        }
    });
}

#pragma mark 宫格样式（4 列 + 放大）

static IMP gOrigGridLayoutIMP = NULL;

static void THSXGridLayoutHook(id self, SEL _cmd) {
    if (gOrigGridLayoutIMP) ((void (*)(id, SEL))gOrigGridLayoutIMP)(self, _cmd);
    [THSXTools applySheetStyleToGridVC:(UIViewController *)self force:NO];
}

+ (void)installGridLayoutHook {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = NSClassFromString(@"_TtC6HXGrid28HXHomePageGridViewController");
        if (!cls) return;
        Method m = class_getInstanceMethod(cls, @selector(viewDidLayoutSubviews));
        if (!m) return;
        gOrigGridLayoutIMP = method_getImplementation(m);
        method_setImplementation(m, (IMP)THSXGridLayoutHook);
    });
}

+ (void)applySheetStyleToGridVC:(UIViewController *)vc force:(BOOL)force {
    if (!vc || !vc.isViewLoaded) return;
    if (!force) {
        UIWindow *win = vc.view.window;
        if (!win || win.tag != THSX_SHEET_TAG) return;
    }
    UICollectionView *cv = THSXFirstCollectionView(vc.view, 0);
    if (!cv || ![cv.collectionViewLayout isKindOfClass:[UICollectionViewFlowLayout class]]) return;
    CGFloat w = cv.bounds.size.width;
    if (w < 10) return;

    UICollectionViewFlowLayout *flow = (UICollectionViewFlowLayout *)cv.collectionViewLayout;
    CGFloat itemW = w / 4.0;
    if (fabs(flow.itemSize.width - itemW) > 0.5 || fabs(flow.itemSize.height - 88) > 0.5) {
        flow.itemSize = CGSizeMake(itemW, 88);
        flow.minimumInteritemSpacing = 0;
        flow.minimumLineSpacing = 4;
        [flow invalidateLayout];
    }
    for (UICollectionViewCell *cell in cv.visibleCells) {
        if (CGAffineTransformEqualToTransform(cell.contentView.transform, CGAffineTransformIdentity)) {
            cell.contentView.transform = CGAffineTransformMakeScale(1.22, 1.22);
        }
    }
}

#if THSX_DIAG
static NSString *THSXDescribeValueDiag(id value) {
    if (!value) return @"nil";
    if ([value isKindOfClass:[NSString class]]) return (NSString *)value;
    if ([value isKindOfClass:[NSArray class]]) return [NSString stringWithFormat:@"NSArray(%lu)", (unsigned long)[(NSArray *)value count]];
    if ([value isKindOfClass:[NSDictionary class]]) return [NSString stringWithFormat:@"NSDictionary(%lu)", (unsigned long)[(NSDictionary *)value count]];
    return [NSString stringWithFormat:@"%@ %@", NSStringFromClass([value class]), value];
}

static long THSXAppInfoDicCountDiag(void) {
    id mgr = THSXCacheManager();
    id dic = nil;
    @try { dic = [mgr valueForKey:@"appIdInfoDic"]; } @catch (NSException *e) {}
    return [dic isKindOfClass:[NSDictionary class]] ? (long)[(NSDictionary *)dic count] : -1;
}

+ (NSString *)diagnoseText {
    NSMutableString *sb = [NSMutableString string];

    [sb appendString:@"=== 工具浮窗/宫格 数据链诊断 ===\n"];

    // 先尝试让 App 自己的配置加载器读一次本地缓存，并把前后变化记进来
    long dicBefore = THSXAppInfoDicCountDiag();
    THSXLoadLocalProfile();
    BOOL loaded = YES;
    long dicAfter = THSXAppInfoDicCountDiag();
    [sb appendFormat:@"loadProfile: 调用=%d  appIdInfoDic %ld -> %ld\n", loaded, dicBefore, dicAfter];

    Class cls = NSClassFromString(@"HXFeedAppCloudCacheManager");
    [sb appendFormat:@"HXFeedAppCloudCacheManager: %@\n", cls ? @"存在" : @"不存在"];
    id mgr = nil;
    if (cls) {
        SEL selShared = NSSelectorFromString(@"sharedInstance");
        if ([cls respondsToSelector:selShared]) {
            id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
            mgr = fn((id)cls, selShared);
        }
        [sb appendFormat:@"  sharedInstance = %@\n", mgr ? @"有" : @"nil"];
    }
    if (mgr) {
        NSArray<NSString *> *keys = @[
            @"maxGridCount", @"dataType",
            @"myAppArr", @"defaultMyAppArr", @"myAppShowArr",
            @"recentUsingAppArr", @"recommendAppArr", @"defaultRecentUsingAppArr",
            @"appListArr", @"appIdInfoDic",
            @"confAllAppInfoArray", @"confDefaultAppInfoArray",
            @"confRecommendAppInfoArray", @"confRecentAppInfoArray",
            @"confModel", @"feedModel", @"defaultModel",
        ];
        for (NSString *k in keys) {
            id v = nil;
            @try { v = [mgr valueForKey:k]; } @catch (NSException *e) { v = nil; }
            [sb appendFormat:@"  %@ = %@\n", k, THSXDescribeValueDiag(v)];
        }
    }

    if (mgr) {
        SEL sel1 = NSSelectorFromString(@"getMyShowAppArr");
        if ([mgr respondsToSelector:sel1]) {
            id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
            @try {
                id arr = fn(mgr, sel1);
                [sb appendFormat:@"getMyShowAppArr() = %@\n", THSXDescribeValueDiag(arr)];
            } @catch (NSException *e) {
                [sb appendFormat:@"getMyShowAppArr() 抛异常: %@\n", e.reason];
            }
        } else {
            [sb appendString:@"getMyShowAppArr: 无此方法\n"];
        }

        SEL sel2 = NSSelectorFromString(@"getInfosWithSurveyVersionCheck");
        if ([mgr respondsToSelector:sel2]) {
            id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
            @try {
                id arr = fn(mgr, sel2);
                [sb appendFormat:@"getInfosWithSurveyVersionCheck() = %@\n", THSXDescribeValueDiag(arr)];
                if ([arr isKindOfClass:[NSArray class]]) {
                    NSUInteger n = [(NSArray *)arr count];
                    for (NSUInteger i = 0; i < n && i < 30; i++) {
                        id info = [(NSArray *)arr objectAtIndex:i];
                        NSString *title = nil;
                        @try { title = [info valueForKey:@"title"]; } @catch (NSException *e) {}
                        if (![title isKindOfClass:[NSString class]]) {
                            @try { title = [info valueForKey:@"appName"]; } @catch (NSException *e) {}
                        }
                        [sb appendFormat:@"    [%lu] %@ %@\n", (unsigned long)i, THSXNameOf(info),
                         [title isKindOfClass:[NSString class]] ? title : @""];
                    }
                }
            } @catch (NSException *e) {
                [sb appendFormat:@"getInfosWithSurveyVersionCheck() 抛异常: %@\n", e.reason];
            }
        }

        SEL sel3 = NSSelectorFromString(@"getAllConfigAppListArray");
        if ([mgr respondsToSelector:sel3]) {
            id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
            @try {
                id arr = fn(mgr, sel3);
                [sb appendFormat:@"getAllConfigAppListArray() = %@\n", THSXDescribeValueDiag(arr)];
            } @catch (NSException *e) {
                [sb appendFormat:@"getAllConfigAppListArray() 抛异常: %@\n", e.reason];
            }
        }
    }

    UIViewController *probe = [self makeGridVC];
    if (probe) {
        probe.view.frame = CGRectMake(0, 0, 430, 70 * 4);
        [probe.view layoutIfNeeded];
        UICollectionView *cv = THSXFirstCollectionView(probe.view, 0);
        [sb appendFormat:@"探针宫格: vc=%@ collectionView=%@ items=%ld\n",
         THSXNameOf(probe), cv ? @"有" : @"无", cv ? (long)THSXItemCount(cv) : -1];
        id vm = nil;
        @try { vm = [probe valueForKey:@"viewModel"]; } @catch (NSException *e) {}
        if (vm) {
            id models = nil;
            @try { models = [vm valueForKey:@"models"]; } @catch (NSException *e) {}
            [sb appendFormat:@"   viewModel=%@ models=%@\n", THSXNameOf(vm), THSXDescribeValueDiag(models)];
        }
    } else {
        [sb appendString:@"探针宫格: 创建失败\n"];
    }

    [sb appendFormat:@"预热首页 VC = %@\n", gWarmHomeVC ? THSXNameOf(gWarmHomeVC) : @"nil"];
    return sb;
}
#endif

@end

#pragma mark - 诊断（仅诊断包编译）

