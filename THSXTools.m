//
//  THSXTools.m
//

#import "THSXTools.h"
#import "THSXDiag.h"
#import <objc/message.h>
#import <objc/runtime.h>

static UIWindow *gToolsWindow = nil;
static UIViewController *gSheetHost = nil;
static UIView *gSheetView = nil;
static __weak UIView *gGestureView = nil;
static UIViewController *gWarmHomeVC = nil;
static dispatch_source_t gWatchTimer = nil;

#pragma mark - 前置声明（宿主 VC 里要用）

@interface THSXTools (SheetStyle)
+ (void)applySheetStyleToGridVC:(UIViewController *)vc force:(BOOL)force;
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
        UIWindow *win = [THSXDiag keyWindow];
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

@implementation THSXSheetHostVC {
    BOOL _styling;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    self.dimView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.dimView.backgroundColor = THSXSheetDimColor();
    self.dimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UITapGestureRecognizer *dimTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)];
    [self.dimView addGestureRecognizer:dimTap];
    [self.view addSubview:self.dimView];

    self.card = [[UIView alloc] initWithFrame:CGRectZero];
    self.card.backgroundColor = THSXSheetCardColor();
    self.card.layer.cornerRadius = 18;
    self.card.layer.borderWidth = 1;
    self.card.layer.borderColor = THSXSheetBorderColor().CGColor;
    self.card.clipsToBounds = YES;
    [self.view addSubview:self.card];

    // 底栏区域：透明拦截层，点一下就关浮窗（不遮挡、不变暗，只是把点击用来关闭）
    self.tabCatcher = [[UIView alloc] initWithFrame:CGRectZero];
    self.tabCatcher.backgroundColor = [UIColor clearColor];
    UITapGestureRecognizer *tabTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)];
    [self.tabCatcher addGestureRecognizer:tabTap];
    [self.view addSubview:self.tabCatcher];

    // 拖拽把手
    UIView *handle = [[UIView alloc] initWithFrame:CGRectMake(0, 8, 40, 4)];
    handle.backgroundColor = THSXSheetHandleColor();
    handle.layer.cornerRadius = 2;
    handle.tag = 0x7B5D0004;
    [self.card addSubview:handle];

    // 宫格 VC（App 自己的 HXHomePageGridViewController）
    if (self.gridVC) {
        [self addChildViewController:self.gridVC];
        self.gridVC.view.backgroundColor = [UIColor clearColor];
        [self.card addSubview:self.gridVC.view];
        [self.gridVC didMoveToParentViewController:self];
    }

    // 点一下宫格：收起浮窗（让 App 的跳转能露出来）
    UITapGestureRecognizer *gridTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(onGridTap)];
    gridTap.cancelsTouchesInView = NO;
    gridTap.delaysTouchesEnded = NO;
    gridTap.delegate = self;
    [self.card addGestureRecognizer:gridTap];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    // 只在点到宫格区域时收起
    if ([touch.view isDescendantOfView:self.gridVC.view]) return YES;
    return NO;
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

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutCard];
}

- (NSInteger)gridItemCount {
    UICollectionView *cv = THSXFirstCollectionView(self.gridVC.view, 0);
    return cv ? THSXItemCount(cv) : -1;
}

- (void)layoutCard {
    if (self.closing) return;
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;
    CGFloat cardW = W - 16;

    CGFloat tabH = [THSXTools tabBarHeight];
    if (tabH <= 0) tabH = 83;

    // 遮罩只盖到工具栏上方，底栏保留本色
    self.dimView.frame = CGRectMake(0, 0, W, H - tabH);
    self.dimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tabCatcher.frame = CGRectMake(0, H - tabH, W, tabH);
    [self.view bringSubviewToFront:self.tabCatcher];

    CGFloat maxCardH = H - tabH - 16 - 56;   // 顶部至少留 56pt

    NSInteger cols = 4;
    CGFloat rowH = 88;
    NSInteger items = [self gridItemCount];
    NSInteger rows = items > 0 ? (items + cols - 1) / cols : 3;
    if (rows < 2) rows = 2;
    NSInteger maxRows = (NSInteger)((maxCardH - 24) / rowH);
    if (maxRows < 2) maxRows = 2;
    if (rows > maxRows) rows = maxRows;

    CGFloat cardH = rows * rowH + 40;
    CGFloat cardY = H - tabH - 8 - cardH;
    self.card.frame = CGRectMake(8, cardY, cardW, cardH);

    UIView *handle = [self.card viewWithTag:0x7B5D0004];
    handle.center = CGPointMake(cardW / 2, 10);

    if (self.gridVC && self.gridVC.isViewLoaded) {
        // 多留 8pt，避免最后一行文字被 collectionView 裁掉
        self.gridVC.view.frame = CGRectMake(8, 24, cardW - 16, rows * rowH + 8);
    }
    [self styleGrid];
}

/// 宫格改成 4 列 + 放大，并把 cell 内容整体放大一点
- (void)styleGrid {
    [THSXTools applySheetStyleToGridVC:self.gridVC force:YES];
}

@end

#pragma mark - THSXTools

@interface THSXTools ()
@property (nonatomic, assign) BOOL animating;
+ (BOOL)warmUpHomeDataNow;
+ (BOOL)loadLocalProfile;
+ (void)buildSheetWindow;
+ (void)installGridLayoutHook;
+ (BOOL)tryTapHoldingsItem;
+ (void)applySheetStyleToGridVC:(UIViewController *)vc;
+ (void)applySheetStyleToGridVC:(UIViewController *)vc force:(BOOL)force;
+ (UIView *)tabItemViewAtPoint:(CGPoint)point inBar:(UIView *)bar;+ (UIView *)itemViewAtPoint:(CGPoint)point inView:(UIView *)view from:(UIView *)bar depth:(NSInteger)depth;
+ (NSString *)titleOfTabItemView:(UIView *)view;
+ (NSString *)labelTextIn:(UIView *)view depth:(NSInteger)depth;
@end

@implementation THSXTools

+ (instancetype)shared {
    static THSXTools *instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[THSXTools alloc] init]; });
    return instance;
}

#pragma mark 宫格 VC

+ (UIViewController *)makeGridVC {
    Class cls = NSClassFromString(@"_TtC6HXGrid28HXHomePageGridViewController");
    if (!cls) {
        THSXLog(@"TOOLS 找不到 HXHomePageGridViewController");
        return nil;
    }
    id (*allocFn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id obj = allocFn((id)cls, @selector(alloc));
    SEL sel = NSSelectorFromString(@"initWithUserType:");
    if (![obj respondsToSelector:sel]) {
        THSXLog(@"TOOLS 宫格 VC 没有 initWithUserType:");
        return nil;
    }
    id (*initFn)(id, SEL, unsigned long) = (id (*)(id, SEL, unsigned long))objc_msgSend;
    // 1 = 已登录用户，和 App 自己创建时传的值一致
    return initFn(obj, sel, 1);
}

#pragma mark 数据预热

static id THSXCacheManager(void) {
    Class cls = NSClassFromString(@"HXFeedAppCloudCacheManager");
    if (!cls) return nil;
    SEL sel = NSSelectorFromString(@"sharedInstance");
    if (![cls respondsToSelector:sel]) return nil;
    id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return fn((id)cls, sel);
}

static long THSXCachedAppCount(void) {
    id mgr = THSXCacheManager();
    if (!mgr) return -1;
    id arr = [mgr valueForKey:@"myAppArr"];
    return [arr isKindOfClass:[NSArray class]] ? (long)[arr count] : -1;
}

static long THSXAppInfoDicCount(void) {
    id mgr = THSXCacheManager();
    if (!mgr) return -1;
    id dic = [mgr valueForKey:@"appIdInfoDic"];
    return [dic isKindOfClass:[NSDictionary class]] ? (long)[dic count] : -1;
}

/// 让 App 自己的配置加载器把本地缓存的配置 JSON 灌进 HXFeedAppCloudCacheManager
+ (BOOL)loadLocalProfile {
    Class cls = NSClassFromString(@"HXFeedAppManagerDataService");
    if (!cls) {
        THSXLog(@"TOOLS 找不到 HXFeedAppManagerDataService");
        return NO;
    }
    SEL selLocal = NSSelectorFromString(@"getLocalFileString");
    if ([cls respondsToSelector:selLocal]) {
        id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
        id s = fn((id)cls, selLocal);
        THSXLog(@"TOOLS 本地配置 JSON 长度=%ld",
                [s isKindOfClass:[NSString class]] ? (long)[(NSString *)s length] : -1);
    }
    SEL selLoad = NSSelectorFromString(@"loadProfile");
    if (![cls respondsToSelector:selLoad]) {
        THSXLog(@"TOOLS HXFeedAppManagerDataService 没有 loadProfile");
        return NO;
    }
    void (*fn)(id, SEL) = (void (*)(id, SEL))objc_msgSend;
    fn((id)cls, selLoad);
    THSXLog(@"TOOLS 已调用 loadProfile，应用定义字典=%ld", THSXAppInfoDicCount());
    return YES;
}

+ (void)logCacheState {
    Class cls = NSClassFromString(@"HXFeedAppCloudCacheManager");
    if (!cls) {
        THSXLog(@"TOOLS 没有 HXFeedAppCloudCacheManager");
        return;
    }
    id mgr = [cls performSelector:NSSelectorFromString(@"sharedInstance")];
    if (!mgr) return;
    long maxGrid = 0;
    SEL selMax = NSSelectorFromString(@"maxGridCount");
    if ([mgr respondsToSelector:selMax]) {
        long (*fn)(id, SEL) = (long (*)(id, SEL))objc_msgSend;
        maxGrid = fn(mgr, selMax);
    }
    id arr = [mgr valueForKey:@"myAppArr"];
    id show = [mgr valueForKey:@"myAppShowArr"];
    id dic = [mgr valueForKey:@"appIdInfoDic"];
    id confAll = [mgr valueForKey:@"confAllAppInfoArray"];
    id confModel = [mgr valueForKey:@"confModel"];
    THSXLog(@"TOOLS 缓存 maxGrid=%ld myAppArr=%ld showArr=%ld appInfoDic=%ld confAll=%ld confModel=%@",
            maxGrid,
            (long)([arr isKindOfClass:[NSArray class]] ? [arr count] : -1),
            (long)([show isKindOfClass:[NSArray class]] ? [show count] : -1),
            (long)([dic isKindOfClass:[NSDictionary class]] ? [dic count] : -1),
            (long)([confAll isKindOfClass:[NSArray class]] ? [confAll count] : -1),
            confModel ? @"有" : @"nil");
}

/// 同步预热：把首页 VC 建出来（不显示），触发 App 自己的"我的应用"加载
+ (BOOL)warmUpHomeDataNow {
    if (gWarmHomeVC) return YES;

    // 1) 先让 App 自己的配置加载器读本地缓存（这一步才会填 confModel / appIdInfoDic）
    [self loadLocalProfile];

    // 2) 再让缓存管理器对齐一次（默认应用 + 用户配置）
    Class cacheCls = NSClassFromString(@"HXFeedAppCloudCacheManager");
    if (cacheCls) {
        id mgr = [cacheCls performSelector:NSSelectorFromString(@"sharedInstance")];
        SEL selCheck = NSSelectorFromString(@"checkMyAppState");
        if (mgr && [mgr respondsToSelector:selCheck]) {
            void (*fn)(id, SEL) = (void (*)(id, SEL))objc_msgSend;
            fn(mgr, selCheck);
        }
    }

    Class cls = NSClassFromString(@"_TtC13HXAMFrontPage38HXHomePageRegisteredUserViewController");
    if (!cls) {
        THSXLog(@"TOOLS 找不到首页 VC，无法预热");
        return NO;
    }
    id (*allocFn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    id obj = allocFn((id)cls, @selector(alloc));
    SEL sel = @selector(init);
    if (![obj respondsToSelector:sel]) {
        THSXLog(@"TOOLS 首页 VC 不响应 init");
        return NO;
    }
    UIViewController *vc = ((id (*)(id, SEL))objc_msgSend)(obj, sel);
    if (!vc) return NO;

    CGRect screen = [UIScreen mainScreen].bounds;
    vc.view.frame = screen;
    [vc.view layoutIfNeeded];
    if ([vc respondsToSelector:@selector(viewWillAppear:)]) {
        [vc viewWillAppear:NO];
    }
    if ([vc respondsToSelector:@selector(viewDidAppear:)]) {
        [vc viewDidAppear:NO];
    }
    gWarmHomeVC = vc;

    // 如果配置模型已经在，但应用定义字典还没建，手动补一次 setFeedModel:
    Class cacheCls2 = NSClassFromString(@"HXFeedAppCloudCacheManager");
    if (cacheCls2) {
        id mgr = [cacheCls2 performSelector:NSSelectorFromString(@"sharedInstance")];
        id model = [mgr valueForKey:@"confModel"];
        id dic = [mgr valueForKey:@"appIdInfoDic"];
        BOOL dicEmpty = (![dic isKindOfClass:[NSDictionary class]] || [dic count] == 0);
        if (mgr && model && dicEmpty) {
            SEL selFeed = NSSelectorFromString(@"setFeedModel:");
            if ([mgr respondsToSelector:selFeed]) {
                void (*fn)(id, SEL, id) = (void (*)(id, SEL, id))objc_msgSend;
                fn(mgr, selFeed, model);
                THSXLog(@"TOOLS 补调 setFeedModel: 重建应用定义字典");
            }
        }
    }

    THSXLog(@"TOOLS 首页已预热 %@ 我的应用=%ld", THSXNameOf(vc), THSXCachedAppCount());
    [self logCacheState];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        THSXLog(@"TOOLS 预热 1.6s 后复查");
        [self logCacheState];
    });
    return YES;
}

+ (void)warmUpHomeData {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self warmUpHomeDataNow];
    });
}

#pragma mark 长按手势

+ (UIViewController *)findTabController:(UIViewController *)vc depth:(NSInteger)depth {
    if (!vc || depth > 10) return nil;
    if ([vc isKindOfClass:NSClassFromString(@"TabBarControllerEx")]) return vc;
    if ([vc isKindOfClass:[UITabBarController class]]) return vc;
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *r = [self findTabController:child depth:depth + 1];
        if (r) return r;
    }
    return nil;
}

+ (CGFloat)tabBarHeight {
    UIWindow *key = [THSXDiag keyWindow];
    if (!key) return 0;
    UIViewController *tabVC = [self findTabController:key.rootViewController depth:0];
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

+ (void)ensureGestureInstalled {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *key = [THSXDiag keyWindow];
        if (!key) return;
        UIViewController *tabVC = [self findTabController:key.rootViewController depth:0];
        if (!tabVC) return;

        UIView *bar = nil;
        SEL sel = NSSelectorFromString(@"tabView");
        if ([tabVC respondsToSelector:sel]) {
            id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
            bar = fn(tabVC, sel);
        }
        if (![bar isKindOfClass:[UIView class]] || bar.bounds.size.height < 20) bar = tabVC.view;
        if (gGestureView == bar) return;

        UILongPressGestureRecognizer *lp =
            [[UILongPressGestureRecognizer alloc] initWithTarget:[THSXTools shared]
                                                          action:@selector(onLongPress:)];
        lp.minimumPressDuration = 0.4;
        lp.cancelsTouchesInView = NO;
        [bar addGestureRecognizer:lp];
        gGestureView = bar;
        THSXLog(@"TOOLS 长按手势已装在 %@", THSXNameOf(bar));
    });
}

- (void)onLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    UIView *bar = g.view;
    if (!bar) return;
    CGPoint p = [g locationInView:bar];
    UIView *itemView = [THSXTools tabItemViewAtPoint:p inBar:bar];
    NSString *title = itemView ? [THSXTools titleOfTabItemView:itemView] : nil;
    if ([title containsString:@"行情"]) {
        [THSXTools show];
        return;
    }
    if ([title containsString:@"自选"]) {
        THSXLog(@"TOOLS 长按自选 → 跳持仓股");
        [THSXTools jumpToHoldings];
        return;
    }
    THSXLog(@"TOOLS 长按不在行情/自选上（%@），忽略", title.length ? title : @"未识别");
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
    UIWindow *key = [THSXDiag keyWindow];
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
        // 没找到按钮就顺着祖先找最近的可点击控件
        UIView *p = label.superview;
        NSInteger g2 = 0;
        while (p && g2++ < 6) {
            if ([p isKindOfClass:[UIControl class]]) {
                [(UIControl *)p sendActionsForControlEvents:UIControlEventTouchUpInside];
                THSXLog(@"WATCH 点击持仓股（control=%@）", THSXNameOf(p));
                return YES;
            }
            p = p.superview;
        }
        THSXLog(@"WATCH 找到『持仓股』但没找到可点击控件");
        return NO;
    }
    [btn sendActionsForControlEvents:UIControlEventTouchUpInside];
    THSXLog(@"WATCH 已点击持仓股（btn=%@ item=%@ hidden=%d）",
            THSXNameOf(btn), THSXNameOf(item), (int)item.hidden);
    return YES;
}

+ (void)jumpToHoldings {
    dispatch_async(dispatch_get_main_queue(), ^{
        UIWindow *key = [THSXDiag keyWindow];
        if (!key) return;

        // 先切到自选页
        UIViewController *tabVC = [self findTabController:key.rootViewController depth:0];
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

        // 自选页渲染出来后点「持仓股」，最多重试 4 次
        NSArray<NSNumber *> *delays = @[@0.35, @0.8, @1.4, @2.2];
        for (NSNumber *d in delays) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(d.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                if ([self tryTapHoldingsItem]) {
                    THSXLog(@"WATCH 持仓股跳转完成（延迟 %.2fs）", d.doubleValue);
                }
            });
        }
    });
}

+ (UIView *)tabItemViewAtPoint:(CGPoint)point inBar:(UIView *)bar {
    return [self itemViewAtPoint:point inView:bar from:bar depth:0];
}

+ (UIView *)itemViewAtPoint:(CGPoint)point inView:(UIView *)view from:(UIView *)bar depth:(NSInteger)depth {
    if (!view || depth > 8) return nil;
    NSString *name = THSXNameOf(view);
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

#pragma mark 浮窗

+ (void)show {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gToolsWindow) return;
        BOOL warmed = NO;
        if (THSXCachedAppCount() <= 1 && !gWarmHomeVC) {
            warmed = [self warmUpHomeDataNow];
        }
        if (warmed) {
            // 刚预热完，给 App 的加载回调留一点时间再建宫格
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [self buildSheetWindow];
            });
        } else {
            [self buildSheetWindow];
        }
    });
}

+ (void)buildSheetWindow {
    if (gToolsWindow) return;
    [self installGridLayoutHook];
    {
        UIWindow *key = [THSXDiag keyWindow];
        if (!key) {
            THSXLog(@"TOOLS 没拿到 keyWindow，无法呼出");
            return;
        }
        UIWindow *win = nil;
        CGRect screen = [UIScreen mainScreen].bounds;
        if (@available(iOS 13.0, *)) {
            if (key.windowScene) win = [[UIWindow alloc] initWithWindowScene:key.windowScene];
        }
        if (!win) win = [[UIWindow alloc] initWithFrame:screen];
        win.frame = screen;
        win.windowLevel = UIWindowLevelAlert + 5;
        win.backgroundColor = [UIColor clearColor];
        win.tag = 0x7B5D0003;

        THSXSheetHostVC *host = [[THSXSheetHostVC alloc] init];
        host.gridVC = [self makeGridVC];
        win.rootViewController = host;
        win.hidden = NO;

        gToolsWindow = win;
        gSheetHost = host;
        (void)host.view;          // 强制触发 viewDidLoad，card 才有值
        gSheetView = host.card;

        // 从屏幕底部滑上来（用 frame 动画，避免 transform 与布局互相打架）
        CGRect target = host.card.frame;
        CGRect start = target;
        start.origin.y = screen.size.height;
        host.card.frame = start;
        host.dimView.alpha = 0;
        [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            host.card.frame = target;
            host.dimView.alpha = 1;
        } completion:nil];

        // 布局完成后再补两次样式（防止首帧时 cell 还没创建）
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [host styleGrid]; });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.1 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [host styleGrid]; });

        UICollectionView *cv = host.gridVC ? THSXFirstCollectionView(host.gridVC.view, 0) : nil;
        NSInteger items = cv ? THSXItemCount(cv) : -1;
        [THSXDiag event:@"TOOLS 浮窗已打开（gridVC=%@ items=%ld 我的应用=%ld）",
         THSXNameOf(host.gridVC), (long)items, THSXCachedAppCount()];
        if (items <= 1) {
            THSXLog(@"TOOLS 宫格数据不足（items=%ld），App 的'我的应用'可能还没加载", (long)items);
        }
    }
}

+ (void)hide {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gToolsWindow || !gSheetView) return;
        THSXSheetHostVC *host = [gSheetHost isKindOfClass:[THSXSheetHostVC class]] ? (THSXSheetHostVC *)gSheetHost : nil;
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

+ (void)startWatching {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gWatchTimer) return;
            gWatchTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(gWatchTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                                      (uint64_t)(2.0 * NSEC_PER_SEC),
                                      (uint64_t)(0.3 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gWatchTimer, ^{
                [self ensureGestureInstalled];
            });
            dispatch_resume(gWatchTimer);
            [self installGridLayoutHook];
        });
    });
}

#pragma mark - 浮窗宫格样式（4 列 + 放大）

static IMP gOrigGridLayoutIMP = NULL;

static void THSXGridLayoutHook(id self, SEL _cmd) {
    if (gOrigGridLayoutIMP) ((void (*)(id, SEL))gOrigGridLayoutIMP)(self, _cmd);
    [THSXTools applySheetStyleToGridVC:(UIViewController *)self];
}

+ (void)installGridLayoutHook {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = NSClassFromString(@"_TtC6HXGrid28HXHomePageGridViewController");
        if (!cls) {
            THSXLog(@"TOOLS 没有宫格 VC 类，无法 hook 布局");
            return;
        }
        Method m = class_getInstanceMethod(cls, @selector(viewDidLayoutSubviews));
        if (!m) {
            THSXLog(@"TOOLS 宫格 VC 没有 viewDidLayoutSubviews");
            return;
        }
        gOrigGridLayoutIMP = method_getImplementation(m);
        method_setImplementation(m, (IMP)THSXGridLayoutHook);
        THSXLog(@"TOOLS 已 hook 宫格 VC 的 viewDidLayoutSubviews");
    });
}

+ (void)applySheetStyleToGridVC:(UIViewController *)vc {
    [self applySheetStyleToGridVC:vc force:NO];
}

+ (void)applySheetStyleToGridVC:(UIViewController *)vc force:(BOOL)force {
    if (!vc || !vc.isViewLoaded) return;
    if (!force) {
        UIWindow *win = vc.view.window;
        if (!win || win.tag != 0x7B5D0003) return;   // 只改浮窗里的宫格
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
        THSXLog(@"TOOLS 浮窗宫格 itemSize=%.0fx88 items=%ld", itemW, (long)THSXItemCount(cv));
    }
    NSUInteger scaled = 0;
    for (UICollectionViewCell *cell in cv.visibleCells) {
        if (CGAffineTransformEqualToTransform(cell.contentView.transform, CGAffineTransformIdentity)) {
            cell.contentView.transform = CGAffineTransformMakeScale(1.22, 1.22);
            scaled++;
        }
    }
    if (scaled) {
        THSXLog(@"TOOLS 宫格 cell 放大 %lu 个", (unsigned long)scaled);
    }
}

#pragma mark - 诊断

static NSString *THSXDescribeValue(id value) {
    if (!value) return @"nil";
    if ([value isKindOfClass:[NSArray class]]) {
        return [NSString stringWithFormat:@"NSArray(%lu)", (unsigned long)[(NSArray *)value count]];
    }
    if ([value isKindOfClass:[NSDictionary class]]) {
        return [NSString stringWithFormat:@"NSDictionary(%lu)", (unsigned long)[(NSDictionary *)value count]];
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *s = (NSString *)value;
        NSString *cut = s.length > 40 ? [[s substringToIndex:40] stringByAppendingString:@"…"] : s;
        return [NSString stringWithFormat:@"\"%@\"", cut];
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)value stringValue];
    }
    return THSXNameOf(value);
}

+ (NSString *)diagnoseText {
    NSMutableString *sb = [NSMutableString string];

    [sb appendString:@"=== 工具浮窗/宫格 数据链诊断 ===\n"];

    // 先尝试让 App 自己的配置加载器读一次本地缓存，并把前后变化记进来
    long dicBefore = THSXAppInfoDicCount();
    BOOL loaded = [self loadLocalProfile];
    long dicAfter = THSXAppInfoDicCount();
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
            [sb appendFormat:@"  %@ = %@\n", k, THSXDescribeValue(v)];
        }
    }

    if (mgr) {
        SEL sel1 = NSSelectorFromString(@"getMyShowAppArr");
        if ([mgr respondsToSelector:sel1]) {
            id (*fn)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
            @try {
                id arr = fn(mgr, sel1);
                [sb appendFormat:@"getMyShowAppArr() = %@\n", THSXDescribeValue(arr)];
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
                [sb appendFormat:@"getInfosWithSurveyVersionCheck() = %@\n", THSXDescribeValue(arr)];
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
                [sb appendFormat:@"getAllConfigAppListArray() = %@\n", THSXDescribeValue(arr)];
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
            [sb appendFormat:@"   viewModel=%@ models=%@\n", THSXNameOf(vm), THSXDescribeValue(models)];
        }
    } else {
        [sb appendString:@"探针宫格: 创建失败\n"];
    }

    [sb appendFormat:@"预热首页 VC = %@\n", gWarmHomeVC ? THSXNameOf(gWarmHomeVC) : @"nil"];
    return sb;
}

@end
