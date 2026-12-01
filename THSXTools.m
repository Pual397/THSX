//
//  THSXTools.m
//

#import "THSXTools.h"
#import "THSXDiag.h"
#import <objc/message.h>

static UIWindow *gToolsWindow = nil;
static UIViewController *gSheetHost = nil;
static UIView *gSheetView = nil;
static __weak UIView *gGestureView = nil;
static UIViewController *gWarmHomeVC = nil;
static dispatch_source_t gWatchTimer = nil;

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

#pragma mark - 浮窗宿主

@interface THSXSheetHostVC : UIViewController <UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIViewController *gridVC;
@property (nonatomic, strong) UIView *dimView;
@property (nonatomic, strong) UIView *card;
@end

@implementation THSXSheetHostVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    self.dimView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.dimView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.42];
    self.dimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UITapGestureRecognizer *dimTap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(dismiss)];
    [self.dimView addGestureRecognizer:dimTap];
    [self.view addSubview:self.dimView];

    self.card = [[UIView alloc] initWithFrame:CGRectZero];
    self.card.backgroundColor = [UIColor colorWithRed:0.08 green:0.08 blue:0.09 alpha:0.99];
    self.card.layer.cornerRadius = 18;
    self.card.layer.borderWidth = 1;
    self.card.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.10].CGColor;
    self.card.clipsToBounds = YES;
    [self.view addSubview:self.card];

    // 拖拽把手
    UIView *handle = [[UIView alloc] initWithFrame:CGRectMake(0, 8, 40, 4)];
    handle.backgroundColor = [UIColor colorWithWhite:1 alpha:0.28];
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
    CGFloat W = self.view.bounds.size.width;
    CGFloat H = self.view.bounds.size.height;
    CGFloat cardW = W - 16;

    NSInteger rows = 3;
    if (self.gridVC && self.gridVC.isViewLoaded) {
        UICollectionView *cv = THSXFirstCollectionView(self.gridVC.view, 0);
        NSInteger items = cv ? THSXItemCount(cv) : -1;
        if (items > 0) rows = (items + 4) / 5;
        if (rows < 2) rows = 2;
        if (rows > 4) rows = 4;
    }
    CGFloat rowH = 70;
    CGFloat cardH = rows * rowH + 24;
    CGFloat safeBottom = 0;
    if (@available(iOS 11.0, *)) safeBottom = self.view.safeAreaInsets.bottom;
    if (safeBottom < 8) safeBottom = 8;

    CGFloat targetY = H - cardH - safeBottom;
    self.card.frame = CGRectMake(8, targetY, cardW, cardH);

    UIView *handle = [self.card viewWithTag:0x7B5D0004];
    handle.center = CGPointMake(cardW / 2, 10);

    if (self.gridVC && self.gridVC.isViewLoaded) {
        self.gridVC.view.frame = CGRectMake(8, 20, cardW - 16, cardH - 28);
    }
}

@end

#pragma mark - THSXTools

@interface THSXTools ()
@property (nonatomic, assign) BOOL animating;
+ (BOOL)warmUpHomeDataNow;
+ (void)buildSheetWindow;
+ (UIView *)tabItemViewAtPoint:(CGPoint)point inBar:(UIView *)bar;
+ (UIView *)itemViewAtPoint:(CGPoint)point inView:(UIView *)view from:(UIView *)bar depth:(NSInteger)depth;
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

static long THSXCachedAppCount(void) {
    Class cls = NSClassFromString(@"HXFeedAppCloudCacheManager");
    if (!cls) return -1;
    id mgr = [cls performSelector:NSSelectorFromString(@"sharedInstance")];
    if (!mgr) return -1;
    id arr = [mgr valueForKey:@"myAppArr"];
    return [arr isKindOfClass:[NSArray class]] ? (long)[arr count] : -1;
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

    // 先让缓存管理器自己对齐一次（默认应用 + 用户配置）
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
    if (![title containsString:@"行情"]) {
        THSXLog(@"TOOLS 长按不在行情上（%@），忽略", title.length ? title : @"未识别");
        return;
    }
    [THSXTools show];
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

        // 从屏幕底部滑上来
        host.card.transform = CGAffineTransformMakeTranslation(0, screen.size.height);
        [UIView animateWithDuration:0.28 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
            host.card.transform = CGAffineTransformIdentity;
        } completion:nil];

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
        UIView *sheet = gSheetView;
        [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseIn animations:^{
            sheet.transform = CGAffineTransformMakeTranslation(0, sheet.bounds.size.height + 60);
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
        });
    });
}

@end
