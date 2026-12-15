//
//  THSXPanel.m
//

#import "THSXPanel.h"
#import "THSXDiag.h"
#import "THSXHome.h"
#import "THSXTools.h"
#import "THSXHQ.h"
#import "THSXDetailProbe.h"

#define THSX_WINDOW_TAG 0x7B5D0001

@class THSXPanelVC;

static UIWindow *gBallWindow = nil;
static UIWindow *gPanelWindow = nil;
static UIViewController *gPanelVC = nil;   // 强引用，防止被释放

@interface THSXPanel (Toast)
+ (void)toast:(NSString *)msg;
+ (UIViewController *)presenterForShare;
@end

#pragma mark - 悬浮球

@interface THSXBallVC : UIViewController
@end

@implementation THSXBallVC

- (void)loadView {
    UIButton *ball = [UIButton buttonWithType:UIButtonTypeCustom];
    ball.frame = CGRectMake(0, 0, 54, 54);
    ball.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.72];
    ball.layer.cornerRadius = 27;
    ball.layer.borderWidth = 1.0;
    ball.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.35].CGColor;
    ball.layer.shadowColor = [UIColor blackColor].CGColor;
    ball.layer.shadowOpacity = 0.35;
    ball.layer.shadowRadius = 4;
    ball.layer.shadowOffset = CGSizeMake(0, 2);
    [ball setTitle:@"抓" forState:UIControlStateNormal];
    ball.titleLabel.font = [UIFont boldSystemFontOfSize:16];
    [ball setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    [ball addTarget:self action:@selector(onTap) forControlEvents:UIControlEventTouchUpInside];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(onPan:)];
    [ball addGestureRecognizer:pan];

    UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(onLongPress:)];
    lp.minimumPressDuration = 0.55;
    [ball addGestureRecognizer:lp];

    self.view = ball;
    self.view.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
}

- (void)onTap {
    [[THSXPanel shared] showPanel];
}

- (void)onPan:(UIPanGestureRecognizer *)g {
    UIWindow *win = self.view.window;
    if (!win) return;
    CGPoint t = [g translationInView:nil];
    CGRect f = win.frame;
    f.origin.x += t.x;
    f.origin.y += t.y;
    CGRect screen = [UIScreen mainScreen].bounds;
    f.origin.x = MAX(0, MIN(f.origin.x, screen.size.width - f.size.width));
    f.origin.y = MAX(20, MIN(f.origin.y, screen.size.height - f.size.height - 20));
    win.frame = f;
    [g setTranslation:CGPointZero inView:nil];
    if (g.state == UIGestureRecognizerStateEnded) {
        [[NSUserDefaults standardUserDefaults] setDouble:f.origin.x forKey:@"THSX.ball.x"];
        [[NSUserDefaults standardUserDefaults] setDouble:f.origin.y forKey:@"THSX.ball.y"];
    }
}

- (void)onLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    NSString *text = [THSXDiag snapshotScope:THSXScopeFull];
    NSString *path = [THSXDiag saveAndCopy:text name:@"full"];
    if (path.length && [[NSFileManager defaultManager] fileExistsAtPath:path]) {
        [THSXPanel shareFileAtPath:path];
    } else {
        [THSXPanel toast:@"抓取失败，见 Documents/THSX"];
    }
}

@end

#pragma mark - 面板

@interface THSXPanelVC : UIViewController <UITextFieldDelegate, UIGestureRecognizerDelegate>
@property (nonatomic, strong) UIView *dimView;
@property (nonatomic, strong) UIView *card;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UITextField *keywordField;
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) NSArray<UIButton *> *row1;
@property (nonatomic, strong) NSArray<UIButton *> *row2;
@property (nonatomic, strong) NSArray<UIButton *> *row3;
@property (nonatomic, copy) NSString *lastCapturePath;
- (void)captureFull;
- (void)captureTabBar;
- (void)showTabBarReport;
- (void)capture:(THSXScope)scope tag:(NSString *)tag;
- (void)dumpClasses;
- (void)copyAll;
- (void)shareLast;
- (void)clearEvents;
- (void)close;
- (void)toggleHQClean;
- (void)scanHQPage;
- (void)toggleHome;
- (void)rowsMinus;
- (void)rowsPlus;
- (void)applyHome;
- (void)showTools;
- (void)showToolsDiagnose;
- (void)refreshHomeButtons;
@end

@implementation THSXPanelVC

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor clearColor];

    self.dimView = [[UIView alloc] initWithFrame:self.view.bounds];
    self.dimView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45];
    self.dimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self.view addSubview:self.dimView];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(close)];
    tap.delegate = self;
    [self.dimView addGestureRecognizer:tap];

    self.card = [[UIView alloc] initWithFrame:CGRectZero];
    self.card.backgroundColor = [UIColor colorWithRed:0.11 green:0.11 blue:0.12 alpha:0.98];
    self.card.layer.cornerRadius = 14;
    self.card.layer.borderWidth = 1;
    self.card.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.10].CGColor;
    self.card.clipsToBounds = YES;
    [self.view addSubview:self.card];

    self.titleLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.titleLabel.text = @"同花顺至尊版 · 诊断面板";
    self.titleLabel.textColor = [UIColor colorWithWhite:0.95 alpha:1];
    self.titleLabel.font = [UIFont boldSystemFontOfSize:15];
    [self.card addSubview:self.titleLabel];

    self.row1 = @[
        [self button:@"抓现场" action:@selector(captureFull)],
        [self button:@"只抓底栏" action:@selector(captureTabBar)],
        [self button:@"底栏诊断" action:@selector(showTabBarReport)],
        [self button:@"类结构" action:@selector(dumpClasses)],
    ];
    for (UIButton *b in self.row1) [self.card addSubview:b];

    self.row2 = @[
        [self button:@"工具浮窗" action:@selector(showTools)],
        [self button:@"工具诊断" action:@selector(showToolsDiagnose)],
        [self button:@"行情清理" action:@selector(toggleHQClean)],
        [self button:@"行情扫描" action:@selector(scanHQPage)],
        [self button:@"详情探测" action:@selector(probeDetail)],
    ];
    for (UIButton *b in self.row2) [self.card addSubview:b];

    self.keywordField = [[UITextField alloc] initWithFrame:CGRectZero];
    self.keywordField.placeholder = @"类名关键字（默认 TabBar，空=不按关键字）";
    self.keywordField.text = @"TabBar";
    self.keywordField.textColor = [UIColor colorWithWhite:0.95 alpha:1];
    self.keywordField.font = [UIFont systemFontOfSize:12];
    self.keywordField.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    self.keywordField.layer.cornerRadius = 6;
    self.keywordField.returnKeyType = UIReturnKeyDone;
    self.keywordField.delegate = self;
    self.keywordField.autocorrectionType = UITextAutocorrectionTypeNo;
    self.keywordField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    UIView *pad = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 8, 30)];
    self.keywordField.leftView = pad;
    self.keywordField.leftViewMode = UITextFieldViewModeAlways;
    [self.card addSubview:self.keywordField];

    self.textView = [[UITextView alloc] initWithFrame:CGRectZero];
    self.textView.editable = NO;
    self.textView.selectable = YES;
    self.textView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.55];
    self.textView.textColor = [UIColor colorWithRed:0.72 green:0.95 blue:0.75 alpha:1];
    if (@available(iOS 13.0, *)) {
        self.textView.font = [UIFont monospacedSystemFontOfSize:9 weight:UIFontWeightRegular];
    } else {
        self.textView.font = [UIFont fontWithName:@"Menlo" size:9];
    }
    self.textView.textContainerInset = UIEdgeInsetsMake(6, 6, 6, 6);
    self.textView.layer.cornerRadius = 8;
    self.textView.text = @"抓取后会生成 txt 文件并自动弹出分享菜单（可 AirDrop / 存到「文件」/ 发微信）。\n"
                          "「工具浮窗」= 直接弹工具宫格；「工具诊断」= 一次性打印宫格数据链所有关键字段（排障用）。\n"
                          "长按底栏『行情』0.4 秒同样可以呼出工具浮窗。\n"
                          "长按悬浮球 = 抓全量现场。文件在 App 的 Documents/THSX/ 目录。";
    [self.card addSubview:self.textView];

    self.statusLabel = [[UILabel alloc] initWithFrame:CGRectZero];
    self.statusLabel.textColor = [UIColor colorWithRed:0.5 green:0.9 blue:0.5 alpha:1];
    self.statusLabel.font = [UIFont systemFontOfSize:9];
    self.statusLabel.numberOfLines = 2;
    self.statusLabel.text = @"就绪";
    [self.card addSubview:self.statusLabel];

    self.row3 = @[
        [self button:@"复制" action:@selector(copyAll)],
        [self button:@"分享" action:@selector(shareLast)],
        [self button:@"清空事件" action:@selector(clearEvents)],
        [self button:@"关闭" action:@selector(close)],
    ];
    for (UIButton *b in self.row3) [self.card addSubview:b];
}

- (UIButton *)button:(NSString *)title action:(SEL)sel {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor colorWithWhite:0.95 alpha:1] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    b.layer.cornerRadius = 8;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGRect bounds = self.view.bounds;
    CGFloat w = MIN(374, bounds.size.width - 16);
    CGFloat h = bounds.size.height - 150;
    CGFloat x = (bounds.size.width - w) / 2;
    CGFloat y = 88;
    self.card.frame = CGRectMake(x, y, w, h);

    CGFloat pad = 12;
    CGFloat cw = w - pad * 2;
    self.titleLabel.frame = CGRectMake(pad, 10, cw, 22);

    CGFloat rowH = 34;
    CGFloat gap = 8;
    NSUInteger n12 = MAX(self.row1.count, self.row2.count);
    if (n12 < 4) n12 = 4;
    CGFloat bw1 = (cw - gap * (CGFloat)(n12 - 1)) / (CGFloat)n12;
    CGFloat by = 40;
    for (NSUInteger i = 0; i < self.row1.count; i++) {
        self.row1[i].frame = CGRectMake(pad + i * (bw1 + gap), by, bw1, rowH);
    }

    CGFloat byHome = by + rowH + 8;
    for (NSUInteger i = 0; i < self.row2.count; i++) {
        self.row2[i].frame = CGRectMake(pad + i * (bw1 + gap), byHome, bw1, rowH);
    }

    CGFloat ky = byHome + rowH + 8;
    self.keywordField.frame = CGRectMake(pad, ky, cw, 30);

    CGFloat bottomH = 34;
    CGFloat statusH = 26;
    CGFloat ty = ky + 30 + 8;
    CGFloat th = h - ty - statusH - bottomH - 20;
    self.textView.frame = CGRectMake(pad, ty, cw, MAX(60, th));

    self.statusLabel.frame = CGRectMake(pad, ty + self.textView.frame.size.height + 4, cw, statusH);

    CGFloat by3 = h - bottomH - 10;
    CGFloat bw3 = (cw - gap * 3) / 4;
    for (NSUInteger i = 0; i < self.row3.count; i++) {
        self.row3[i].frame = CGRectMake(pad + i * (bw3 + gap), by3, bw3, bottomH);
    }
}

#pragma mark 动作

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    if ([touch.view isDescendantOfView:self.card]) return NO;
    return YES;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

- (void)captureFull {
    [self capture:THSXScopeFull tag:@"full"];
}

- (void)captureTabBar {
    [self capture:THSXScopeTabBar tag:@"tabbar"];
}

- (void)showTabBarReport {
    NSString *text = [THSXDiag tabBarReport];
    NSString *path = [THSXDiag saveAndCopy:text name:@"tabbar-report"];
    self.textView.text = text;
    self.lastCapturePath = path;
    self.statusLabel.text = [NSString stringWithFormat:@"底栏诊断 %lu 字符 · %@",
                             (unsigned long)text.length, path.lastPathComponent];
    [self.textView setContentOffset:CGPointZero animated:NO];
    [THSXPanel shareFileAtPath:path];
}

- (void)probeDetail {
    NSString *text = [THSXDetailProbe captureNow];
    if ([text hasPrefix:@"（当前不在"]) {
        self.textView.text = text;
        self.statusLabel.text = @"当前不在详情页";
        return;
    }
    NSString *path = [THSXDiag saveAndCopy:text name:@"detail"];
    self.textView.text = text;
    self.lastCapturePath = path;
    self.statusLabel.text = [NSString stringWithFormat:@"详情探测 %lu 字符 · %@",
                             (unsigned long)text.length, path.lastPathComponent];
    [self.textView setContentOffset:CGPointZero animated:NO];
    [THSXPanel shareFileAtPath:path];
}

- (void)capture:(THSXScope)scope tag:(NSString *)tag {
    NSString *text = [THSXDiag snapshotScope:scope];
    NSString *path = [THSXDiag saveAndCopy:text name:tag];
    self.textView.text = text;
    self.lastCapturePath = path;
    self.statusLabel.text = [NSString stringWithFormat:@"%lu 字符 · %@",
                             (unsigned long)text.length, path.lastPathComponent];
    [self.textView setContentOffset:CGPointZero animated:NO];
    [THSXPanel shareFileAtPath:path];
}

- (void)dumpClasses {
    NSString *kw = [self.keywordField.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (kw.length == 0) kw = @"TabBar";
    NSString *text = [THSXDiag classDumpForKeyword:kw maxClasses:12];
    self.textView.text = text;
    NSString *safe = [[kw componentsSeparatedByCharactersInSet:
                       [[NSCharacterSet alphanumericCharacterSet] invertedSet]] componentsJoinedByString:@""];
    NSString *name = [@"classes-" stringByAppendingString:(safe.length ? safe : @"all")];
    NSString *path = [THSXDiag saveAndCopy:text name:name];
    self.lastCapturePath = path;
    self.statusLabel.text = [NSString stringWithFormat:@"类结构 %@ · %lu 字符 · %@",
                             kw, (unsigned long)text.length, path.lastPathComponent];
    [self.textView setContentOffset:CGPointZero animated:NO];
    [THSXPanel shareFileAtPath:path];
}

- (void)shareLast {
    NSString *path = self.lastCapturePath;
    if (!path.length || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (self.textView.text.length == 0) {
            [THSXPanel toast:@"还没有可分享的内容"];
            return;
        }
        path = [THSXDiag saveAndCopy:self.textView.text name:@"manual"];
        self.lastCapturePath = path;
    }
    [THSXPanel shareFileAtPath:path];
}

- (void)copyAll {
    if (self.textView.text.length == 0) return;
    [UIPasteboard generalPasteboard].string = self.textView.text;
    self.statusLabel.text = [NSString stringWithFormat:@"已复制 %lu 字符到剪贴板", (unsigned long)self.textView.text.length];
}

#pragma mark 首页改造

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshHomeButtons];
}

- (void)refreshHomeButtons {
    BOOL on = [THSXHQ anyCleanEnabled];
    self.statusLabel.text = [NSString stringWithFormat:@"行情清理=%@（%@）· 长按行情呼出工具浮窗",
                             on ? @"开" : @"关",
                             on ? [[THSXHQ cleanTokens] componentsJoinedByString:@","] : @"保持原样"];
}

#pragma mark 行情页清理

- (void)toggleHQClean {
    BOOL on = ![THSXHQ anyCleanEnabled];
    [THSXHQ setCleanEnabled:on];
    [self refreshHomeButtons];
}

- (void)scanHQPage {
    NSString *text = [THSXHQ scanReport];
    NSString *path = [THSXDiag saveAndCopy:text name:@"hq-scan"];
    self.textView.text = text;
    self.lastCapturePath = path;
    self.statusLabel.text = [NSString stringWithFormat:@"行情扫描 %lu 字符 · %@",
                             (unsigned long)text.length, path.lastPathComponent];
    [self.textView setContentOffset:CGPointZero animated:NO];
    [THSXPanel shareFileAtPath:path];
}

- (void)toggleHome {    BOOL on = ![THSXHome enabled];
    [THSXHome setEnabled:on];
    if (on) [THSXHome applyNow];
    else [THSXHome restorePage];
    [self refreshHomeButtons];
}

- (void)rowsMinus {
    [THSXHome setRows:[THSXHome rows] - 1];
    if ([THSXHome enabled]) [THSXHome applyNow];
    [self refreshHomeButtons];
}

- (void)rowsPlus {
    [THSXHome setRows:[THSXHome rows] + 1];
    if ([THSXHome enabled]) [THSXHome applyNow];
    [self refreshHomeButtons];
}

- (void)applyHome {
    if (![THSXHome enabled]) [THSXHome setEnabled:YES];
    [THSXHome applyNow];
    [self refreshHomeButtons];
}

- (void)showTools {
    [[THSXPanel shared] hidePanel];
    [THSXTools show];
}

- (void)showToolsDiagnose {
    NSString *text = [THSXTools diagnoseText];
    NSString *path = [THSXDiag saveAndCopy:text name:@"tools-diag"];
    self.textView.text = text;
    self.lastCapturePath = path;
    self.statusLabel.text = [NSString stringWithFormat:@"工具诊断 %lu 字符 · %@",
                             (unsigned long)text.length, path.lastPathComponent];
    [self.textView setContentOffset:CGPointZero animated:NO];
    [THSXPanel shareFileAtPath:path];
}

- (void)clearEvents {
    [THSXDiag clearEvents];
    self.textView.text = @"";
    self.statusLabel.text = @"事件已清空";
}

- (void)close {
    [self.keywordField resignFirstResponder];
    [[THSXPanel shared] hidePanel];
}

@end

#pragma mark - THSXPanel

@interface THSXPanel ()
@property (nonatomic, assign) BOOL installed;
@end

@implementation THSXPanel

+ (instancetype)shared {
    static THSXPanel *instance = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [[THSXPanel alloc] init]; });
    return instance;
}

+ (UIWindowScene *)activeWindowScene {
    if (@available(iOS 13.0, *)) {
        UIWindowScene *fallback = nil;
        for (UIScene *s in [UIApplication sharedApplication].connectedScenes) {
            if (![s isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)s;
            if (ws.activationState == UISceneActivationStateForegroundActive) return ws;
            if (!fallback) fallback = ws;
        }
        return fallback;
    }
    return nil;
}

+ (UIWindow *)makeWindowAtLevel:(UIWindowLevel)level frame:(CGRect)frame {
    UIWindow *win = nil;
    if (@available(iOS 13.0, *)) {
        UIWindowScene *scene = [self activeWindowScene];
        if (scene) win = [[UIWindow alloc] initWithWindowScene:scene];
    }
    if (!win) win = [[UIWindow alloc] initWithFrame:frame];
    win.frame = frame;
    win.windowLevel = level;
    win.backgroundColor = [UIColor clearColor];
    win.rootViewController = nil;
    win.tag = THSX_WINDOW_TAG;
    return win;
}

+ (void)installWhenReady {
    THSXPanel *panel = [self shared];
    if (panel.installed) return;
    if (![UIApplication sharedApplication]) return;

    UIWindow *key = [THSXDiag keyWindow];
    if (!key) return;

    panel.installed = YES;

    CGRect screen = [UIScreen mainScreen].bounds;
    CGFloat bx = [[NSUserDefaults standardUserDefaults] doubleForKey:@"THSX.ball.x"];
    CGFloat by = [[NSUserDefaults standardUserDefaults] doubleForKey:@"THSX.ball.y"];
    if (bx <= 0 || by <= 0) {
        bx = screen.size.width - 66;
        by = screen.size.height * 0.42;
    }
    gBallWindow = [self makeWindowAtLevel:UIWindowLevelAlert + 8
                                    frame:CGRectMake(bx, by, 54, 54)];
    THSXBallVC *ballVC = [[THSXBallVC alloc] init];
    gBallWindow.rootViewController = ballVC;
    gBallWindow.hidden = NO;

    gPanelWindow = [self makeWindowAtLevel:UIWindowLevelAlert + 9 frame:screen];
    gPanelVC = [[THSXPanelVC alloc] init];
    gPanelWindow.rootViewController = gPanelVC;
    gPanelWindow.hidden = YES;

    [THSXDiag event:@"[THSX] panel installed, keyWindow=%@", THSXNameOf(key)];
    NSLog(@"[THSX] panel installed");
}

+ (void)toast:(NSString *)msg {
    dispatch_async(dispatch_get_main_queue(), ^{
        CGRect screen = [UIScreen mainScreen].bounds;
        UIWindow *w = [self makeWindowAtLevel:UIWindowLevelAlert + 6
                                        frame:CGRectMake(0, screen.size.height - 120, screen.size.width, 40)];
        UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(20, 0, screen.size.width - 40, 40)];
        label.text = msg;
        label.textAlignment = NSTextAlignmentCenter;
        label.textColor = [UIColor whiteColor];
        label.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
        label.backgroundColor = [UIColor colorWithWhite:0 alpha:0.82];
        label.layer.cornerRadius = 10;
        label.clipsToBounds = YES;
        label.numberOfLines = 2;
        label.adjustsFontSizeToFitWidth = YES;
        UIViewController *vc = [[UIViewController alloc] init];
        vc.view.backgroundColor = [UIColor clearColor];
        [vc.view addSubview:label];
        w.rootViewController = vc;
        w.hidden = NO;

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            w.hidden = YES;
        });
    });
}

+ (void)shareFileAtPath:(NSString *)path {
    if (![path isKindOfClass:[NSString class]] || path.length == 0) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
            [self toast:@"文件还没写出来，无法分享"];
            return;
        }
        UIViewController *presenter = [self presenterForShare];
        if (!presenter) {
            [self toast:@"分享菜单已经打开了"];
            return;
        }
        NSURL *url = [NSURL fileURLWithPath:path];
        UIActivityViewController *avc = [[UIActivityViewController alloc]
                                         initWithActivityItems:@[url]
                                         applicationActivities:nil];
        avc.completionWithItemsHandler = ^(UIActivityType type, BOOL completed, NSArray *items, NSError *error) {
            [THSXDiag event:@"[THSX] 分享结束 completed=%d type=%@ err=%@",
             completed, type ?: @"-", error.localizedDescription ?: @"-"];
        };
        if (avc.popoverPresentationController) {
            avc.popoverPresentationController.sourceView = presenter.view;
            avc.popoverPresentationController.sourceRect =
                CGRectMake(CGRectGetMidX(presenter.view.bounds), CGRectGetMidY(presenter.view.bounds), 1, 1);
        }
        [presenter presentViewController:avc animated:YES completion:nil];
        [THSXDiag event:@"[THSX] 弹出分享菜单 %@", path.lastPathComponent];
    });
}

/// 分享用的 presenter：优先用面板窗口（全屏），保证分享菜单不会被 54x54 的悬浮球窗口裁掉
+ (UIViewController *)presenterForShare {
    UIViewController *presenter = nil;
    if (gPanelWindow) {
        gPanelWindow.hidden = NO;
        presenter = gPanelWindow.rootViewController;
    }
    if (!presenter) presenter = [THSXDiag keyWindow].rootViewController;
    while (presenter.presentedViewController) {
        presenter = presenter.presentedViewController;
    }
    if ([presenter isKindOfClass:[UIActivityViewController class]]) return nil;
    return presenter;
}

- (void)showPanel {
    if (!gPanelWindow) {
        [THSXPanel installWhenReady];
    }
    if (!gPanelWindow) {
        [THSXPanel toast:@"面板未就绪：还没拿到 keyWindow"];
        return;
    }
    gPanelWindow.hidden = NO;
    if ([gPanelVC isKindOfClass:[THSXPanelVC class]]) {
        [(THSXPanelVC *)gPanelVC refreshHomeButtons];
    }
    [THSXDiag event:@"[THSX] panel opened"];
}

- (void)hidePanel {
    gPanelWindow.hidden = YES;
    [THSXDiag event:@"[THSX] panel closed"];
}

@end
