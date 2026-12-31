//
//  THSXGroupDrawer.m
//

#import "THSXGroupDrawer.h"
#import "THSXCore.h"
#import <objc/message.h>
#import <objc/runtime.h>
#import <math.h>

#define THSX_PIN_BTN_TAG    0x7B5D0020
#define THSX_PIN_BADGE_TAG  0x7B5D0021

static NSArray<NSString *> *gPinnedCache = nil;
static NSTimeInterval gPinnedCacheAt = 0;
static BOOL gBypassSelectHook = NO;

static const void *kDrawerRowMapsKey = &kDrawerRowMapsKey;         // NSMutableDictionary<NSNumber*, NSArray<NSArray<NSNumber*>*>*>
static const void *kDrawerOrigCountKey = &kDrawerOrigCountKey;     // NSMutableDictionary<NSNumber*, NSNumber*>
static const void *kDrawerGroupNamesKey = &kDrawerGroupNamesKey;   // NSArray<NSString*> from updateAllWatchListGroups:
static const void *kDrawerLastPayloadKey = &kDrawerLastPayloadKey; // last groups payload
static const void *kDrawerActiveSectionKey = &kDrawerActiveSectionKey;

#pragma mark - 配置读写

static NSString *THSXDrawerConfigDir(void) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    return [doc stringByAppendingPathComponent:@"THSX"];
}

static NSString *THSXPinConfigPath(void) {
    return [THSXDrawerConfigDir() stringByAppendingPathComponent:@"pin-groups.txt"];
}

static NSString *THSXGridTogglePath(void) {
    return [THSXDrawerConfigDir() stringByAppendingPathComponent:@"drawer-grid.txt"];
}

#pragma mark - 内部小工具

static NSString *THSXExtractNameFromModel(id obj) {
    if (!obj) return nil;
    if ([obj isKindOfClass:[NSString class]]) return (NSString *)obj;

    static NSArray<NSString *> *directKeys = nil;
    static NSArray<NSString *> *nestedKeys = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        directKeys = @[@"name", @"groupName", @"title", @"displayName"];
        nestedKeys = @[@"groupInfo", @"dynamicInfo", @"mySharingGroupInfo", @"model"];
    });

    for (NSString *k in directKeys) {
        if ([obj respondsToSelector:NSSelectorFromString(k)]) {
            @try {
                id v = [obj valueForKey:k];
                if ([v isKindOfClass:[NSString class]] && [(NSString *)v length] > 0) return (NSString *)v;
            } @catch (NSException *e) {}
        }
    }
    for (NSString *nk in nestedKeys) {
        if ([obj respondsToSelector:NSSelectorFromString(nk)]) {
            @try {
                id sub = [obj valueForKey:nk];
                if (sub && sub != obj) {
                    NSString *r = THSXExtractNameFromModel(sub);
                    if (r.length) return r;
                }
            } @catch (NSException *e) {}
        }
    }
    return nil;
}

static UILabel *THSXFindTitleLabelInCell(UIView *root) {
    if (!root) return nil;
    // 优先直接读 Swift lazy ivar $__lazy_storage_$_titleLabel
    Ivar iv = class_getInstanceVariable([root class], "$__lazy_storage_$_titleLabel");
    if (iv) {
        id val = object_getIvar(root, iv);
        if ([val isKindOfClass:[UILabel class]] && ((UILabel *)val).text.length) {
            return (UILabel *)val;
        }
    }
    // 兜底：找最靠左、非百分比的可见 UILabel
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    UILabel *best = nil;
    CGFloat bestX = 99999;
    NSInteger guard = 0;
    while (stack.count && guard++ < 200) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if (v.hidden || v.alpha < 0.05) continue;
        if (v.tag == THSX_PIN_BADGE_TAG) continue;
        if ([v isKindOfClass:[UILabel class]]) {
            UILabel *lb = (UILabel *)v;
            NSString *t = [lb.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (t.length && ![t hasSuffix:@"%"] && ![t isEqualToString:@"📌"]) {
                CGRect r = [lb convertRect:lb.bounds toView:root];
                if (r.origin.x < bestX) {
                    bestX = r.origin.x;
                    best = lb;
                }
            }
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return best;
}

static UILabel *THSXFindRiseLabelInCell(UIView *root, UILabel *titleLabel) {
    if (!root) return nil;
    Ivar iv = class_getInstanceVariable([root class], "$__lazy_storage_$_riseAndFallLabel");
    if (iv) {
        id val = object_getIvar(root, iv);
        if ([val isKindOfClass:[UILabel class]]) return (UILabel *)val;
    }
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    NSInteger guard = 0;
    while (stack.count && guard++ < 200) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if (v == titleLabel || v.hidden || v.alpha < 0.05) continue;
        if ([v isKindOfClass:[UILabel class]]) {
            UILabel *lb = (UILabel *)v;
            if ([lb.text containsString:@"%"]) return lb;
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return nil;
}

static UIButton *THSXFindMoveToFrontButton(UIView *cell) {
    if (!cell) return nil;
    Ivar iv = class_getInstanceVariable([cell class], "$__lazy_storage_$_moveToFrontButton");
    if (iv) {
        id val = object_getIvar(cell, iv);
        if ([val isKindOfClass:[UIButton class]]) return (UIButton *)val;
    }
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:cell];
    NSInteger guard = 0;
    while (stack.count && guard++ < 200) {
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:[UIButton class]] && v.tag != THSX_PIN_BTN_TAG) {
            UIButton *b = (UIButton *)v;
            for (id target in b.allTargets) {
                NSArray<NSString *> *acts = [b actionsForTarget:target forControlEvent:UIControlEventTouchUpInside];
                for (NSString *a in acts) {
                    if ([a containsString:@"moveToFront"]) return b;
                }
            }
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return nil;
}

static BOOL THSXCellIsSelectedGroup(UIView *cell) {
    if (!cell) return NO;
    Ivar iv = class_getInstanceVariable([cell class], "isSelectCurrentGroup");
    if (iv) {
        ptrdiff_t offset = ivar_getOffset(iv);
        BOOL val = *((BOOL *)((__bridge const void *)cell + offset));
        return val;
    }
    return NO;
}

static UITableView *THSXParentTableView(UIView *v) {
    UIView *cur = v.superview;
    NSInteger g = 0;
    while (cur && g++ < 10) {
        if ([cur isKindOfClass:[UITableView class]]) return (UITableView *)cur;
        cur = cur.superview;
    }
    return nil;
}

static UIViewController *THSXParentDrawerVC(UIView *v) {
    UIResponder *r = v.nextResponder;
    NSInteger g = 0;
    while (r && g++ < 15) {
        if ([r isKindOfClass:[UIViewController class]] &&
            [NSStringFromClass([r class]) containsString:@"GroupDrawerViewController"]) {
            return (UIViewController *)r;
        }
        r = r.nextResponder;
    }
    return nil;
}

static BOOL THSXNameFitsHalfCard(NSString *name) {
    if (!name.length) return YES;
    CGSize sz = [name sizeWithAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:13.0]}];
    return sz.width <= 76.0;
}

static BOOL THSXIsDarkView(UIView *v) {
    if (@available(iOS 13.0, *)) {
        if (v.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark) return YES;
    }
    UIColor *bg = v.backgroundColor;
    if (bg) {
        CGFloat r = 0, g = 0, b = 0, a = 0;
        if ([bg getRed:&r green:&g blue:&b alpha:&a] && a > 0.5) {
            return (0.299 * r + 0.587 * g + 0.114 * b) < 0.5;
        }
    }
    return YES;
}

#pragma mark - 双列卡片 Cell

@interface THSXDrawerCardButton : UIControl
@property (nonatomic, strong) UILabel *nameLabel;
@property (nonatomic, strong) UILabel *pctLabel;
@property (nonatomic, strong) UILabel *pinBadge;
@property (nonatomic, strong) NSIndexPath *origIndexPath;
@property (nonatomic, copy) void (^onTap)(NSIndexPath *origIP);
@property (nonatomic, copy) void (^onLongPress)(UILongPressGestureRecognizer *g);
@end

@implementation THSXDrawerCardButton

- (instancetype)initWithFrame:(CGRect)frame {
    if (self = [super initWithFrame:frame]) {
        self.layer.cornerRadius = 8.0;
        self.clipsToBounds = YES;

        _nameLabel = [[UILabel alloc] init];
        _nameLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightRegular];
        _nameLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        [self addSubview:_nameLabel];

        _pctLabel = [[UILabel alloc] init];
        _pctLabel.font = [UIFont monospacedDigitSystemFontOfSize:12.5 weight:UIFontWeightMedium];
        _pctLabel.textAlignment = NSTextAlignmentRight;
        [self addSubview:_pctLabel];

        _pinBadge = [[UILabel alloc] init];
        _pinBadge.font = [UIFont systemFontOfSize:10.0];
        _pinBadge.text = @"📌";
        _pinBadge.hidden = YES;
        [self addSubview:_pinBadge];

        [self addTarget:self action:@selector(handleTap) forControlEvents:UIControlEventTouchUpInside];

        UILongPressGestureRecognizer *lp = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLP:)];
        lp.minimumPressDuration = 0.45;
        [self addGestureRecognizer:lp];
    }
    return self;
}

- (void)handleTap {
    if (self.onTap && self.origIndexPath) self.onTap(self.origIndexPath);
}

- (void)handleLP:(UILongPressGestureRecognizer *)g {
    if (g.state == UIGestureRecognizerStateBegan && self.onLongPress) {
        self.onLongPress(g);
    }
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    self.alpha = highlighted ? 0.65 : 1.0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.bounds.size.width;
    CGFloat H = self.bounds.size.height;
    CGFloat pad = 8.0;
    CGFloat pctW = _pctLabel.text.length ? MIN(54.0, [_pctLabel sizeThatFits:CGSizeMake(60, H)].width + 2.0) : 0;
    CGFloat leftX = pad;
    if (!_pinBadge.hidden) {
        _pinBadge.frame = CGRectMake(leftX, (H - 14) / 2.0, 13, 14);
        leftX += 14.0;
    }
    _pctLabel.frame = CGRectMake(W - pad - pctW, 0, pctW, H);
    CGFloat nameW = MAX(10.0, W - leftX - pad - pctW - (pctW > 0 ? 4.0 : 0));
    _nameLabel.frame = CGRectMake(leftX, 0, nameW, H);
}

@end

@interface THSXDrawerPairCell : UITableViewCell
@property (nonatomic, strong) THSXDrawerCardButton *leftCard;
@property (nonatomic, strong) THSXDrawerCardButton *rightCard;
@end

@implementation THSXDrawerPairCell

- (instancetype)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if (self = [super initWithStyle:style reuseIdentifier:reuseIdentifier]) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = [UIColor clearColor];
        self.contentView.backgroundColor = [UIColor clearColor];

        _leftCard = [[THSXDrawerCardButton alloc] initWithFrame:CGRectZero];
        _rightCard = [[THSXDrawerCardButton alloc] initWithFrame:CGRectZero];
        [self.contentView addSubview:_leftCard];
        [self.contentView addSubview:_rightCard];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat W = self.contentView.bounds.size.width;
    CGFloat H = self.contentView.bounds.size.height;
    CGFloat padX = 10.0;
    CGFloat gap = 6.0;
    CGFloat padY = 3.0;
    CGFloat cardH = MAX(32.0, H - padY * 2.0);
    CGFloat cardW = (W - padX * 2.0 - gap) / 2.0;

    _leftCard.frame = CGRectMake(padX, padY, cardW, cardH);
    _rightCard.frame = CGRectMake(padX + cardW + gap, padY, cardW, cardH);
}

@end

#pragma mark - THSXGroupDrawer

@implementation THSXGroupDrawer

+ (NSArray<NSString *> *)pinnedNames {
    if (THSXDisabled()) return @[];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (gPinnedCache && now - gPinnedCacheAt < 2.0) return gPinnedCache;

    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *content = [NSString stringWithContentsOfFile:THSXPinConfigPath()
                                                  encoding:NSUTF8StringEncoding
                                                     error:NULL];
    if (content.length) {
        for (NSString *line in [content componentsSeparatedByString:@"\n"]) {
            NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (!t.length || [t hasPrefix:@"#"]) continue;
            if (![out containsObject:t]) [out addObject:t];
        }
    }
    gPinnedCache = [out copy];
    gPinnedCacheAt = now;
    return gPinnedCache;
}

+ (BOOL)isPinned:(NSString *)name {
    if (!name.length) return NO;
    return [[self pinnedNames] containsObject:name];
}

+ (BOOL)togglePin:(NSString *)name {
    NSString *t = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!t.length) return NO;

    NSMutableArray<NSString *> *cur = [[self pinnedNames] mutableCopy];
    BOOL nowPinned = NO;
    if ([cur containsObject:t]) {
        [cur removeObject:t];
        nowPinned = NO;
    } else {
        [cur insertObject:t atIndex:0];
        nowPinned = YES;
    }

    NSString *dir = THSXDrawerConfigDir();
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    NSString *body = cur.count ? [[cur componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] : @"";
    [body writeToFile:THSXPinConfigPath() atomically:YES encoding:NSUTF8StringEncoding error:NULL];

    gPinnedCache = [cur copy];
    gPinnedCacheAt = [NSDate timeIntervalSinceReferenceDate];
    THSXLog(@"DRAWER 分组「%@」%@", t, nowPinned ? @"已永久置顶" : @"已取消置顶");
    return nowPinned;
}

+ (BOOL)isTwoColumnEnabled {
    if (THSXDisabled()) return NO;
    static NSInteger cached = -1;
    static NSTimeInterval at = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (cached >= 0 && now - at < 2.0) return cached == 1;
    at = now;

    NSString *s = [NSString stringWithContentsOfFile:THSXGridTogglePath() encoding:NSUTF8StringEncoding error:NULL];
    if (s == nil) {
        cached = 1;
    } else {
        s = [[s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
        cached = ([s isEqualToString:@"off"] || [s isEqualToString:@"0"] || [s isEqualToString:@"false"]) ? 0 : 1;
    }
    return cached == 1;
}

#pragma mark - 编辑态图钉按钮

+ (void)stylePinButton:(UIButton *)btn pinned:(BOOL)pinned {
    if (@available(iOS 13.0, *)) {
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:15.0 weight:UIImageSymbolWeightMedium];
        UIImage *img = [UIImage systemImageNamed:(pinned ? @"pin.fill" : @"pin") withConfiguration:cfg];
        [btn setImage:img forState:UIControlStateNormal];
        [btn setTitle:nil forState:UIControlStateNormal];
    } else {
        [btn setTitle:@"📌" forState:UIControlStateNormal];
    }
    btn.tintColor = pinned ? [UIColor colorWithRed:1.0 green:0.35 blue:0.21 alpha:1.0]
                           : [UIColor colorWithWhite:0.55 alpha:0.9];
    btn.alpha = pinned ? 1.0 : 0.72;
}

+ (void)onPinButtonTap:(UIButton *)btn {
    UIView *cur = btn.superview;
    UITableViewCell *cell = nil;
    NSInteger g = 0;
    while (cur && g++ < 8) {
        if ([cur isKindOfClass:[UITableViewCell class]]) {
            cell = (UITableViewCell *)cur;
            break;
        }
        cur = cur.superview;
    }
    if (!cell) return;
    UILabel *titleLb = THSXFindTitleLabelInCell(cell);
    NSString *name = [titleLb.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!name.length) return;

    BOOL pinned = [self togglePin:name];
    [self stylePinButton:btn pinned:pinned];

    // 通知底层 HXWatchlistGroupsDataService 立即重读并广播新排序
    Class svcCls = NSClassFromString(@"HXWatchlistGroupsDataService");
    if (svcCls) {
        SEL selShared = NSSelectorFromString(@"shared");
        SEL selRefresh = NSSelectorFromString(@"refreshLocalWatchlistGroups");
        if ([svcCls respondsToSelector:selShared]) {
            id svc = ((id (*)(id, SEL))objc_msgSend)((id)svcCls, selShared);
            if (svc && [svc respondsToSelector:selRefresh]) {
                ((void (*)(id, SEL))objc_msgSend)(svc, selRefresh);
            }
        }
    }

    UIViewController *drawerVC = THSXParentDrawerVC(cell);
    if (drawerVC) {
        [self invalidateLayoutForDrawerVC:drawerVC];
        id lastPayload = objc_getAssociatedObject(drawerVC, kDrawerLastPayloadKey);
        SEL selUpdate = NSSelectorFromString(@"updateAllWatchListGroups:");
        if (lastPayload && [drawerVC respondsToSelector:selUpdate]) {
            ((void (*)(id, SEL, id))objc_msgSend)(drawerVC, selUpdate, lastPayload);
        }
    }
    UITableView *tv = THSXParentTableView(cell);
    if (tv) [tv reloadData];
}

+ (void)layoutEditableCell:(UITableViewCell *)cell {
    if (THSXDisabled() || !cell) return;

    UIButton *moveBtn = THSXFindMoveToFrontButton(cell);
    UIButton *pinBtn = (UIButton *)[cell.contentView viewWithTag:THSX_PIN_BTN_TAG];
    UILabel *titleLb = THSXFindTitleLabelInCell(cell);
    NSString *name = [titleLb.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    BOOL pinned = [self isPinned:name];

    BOOL showEditPin = (moveBtn != nil && !moveBtn.hidden && moveBtn.alpha > 0.1 && moveBtn.frame.size.width > 5.0);
    if (showEditPin) {
        UIView *host = moveBtn.superview ?: cell.contentView;
        if (!pinBtn) {
            pinBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            pinBtn.tag = THSX_PIN_BTN_TAG;
            [pinBtn addTarget:self action:@selector(onPinButtonTap:) forControlEvents:UIControlEventTouchUpInside];
            [host addSubview:pinBtn];
        } else if (pinBtn.superview != host) {
            [host addSubview:pinBtn];
        }
        [self stylePinButton:pinBtn pinned:pinned];
        CGRect mf = moveBtn.frame;
        CGFloat w = MAX(28.0, mf.size.width);
        CGFloat h = MAX(28.0, mf.size.height);
        pinBtn.frame = CGRectMake(mf.origin.x - w - 4.0, mf.origin.y + (mf.size.height - h) / 2.0, w, h);
        pinBtn.hidden = NO;
        [host bringSubviewToFront:pinBtn];
    } else if (pinBtn) {
        pinBtn.hidden = YES;
    }

    // 浏览态单列行：若已置顶则在标题左侧/旁加小 📌 标记
    UILabel *badge = (UILabel *)[cell.contentView viewWithTag:THSX_PIN_BADGE_TAG];
    if (!showEditPin && pinned && titleLb && !titleLb.hidden) {
        if (!badge) {
            badge = [[UILabel alloc] init];
            badge.tag = THSX_PIN_BADGE_TAG;
            badge.font = [UIFont systemFontOfSize:11.0];
            badge.text = @"📌";
            [cell.contentView addSubview:badge];
        }
        CGRect tr = [titleLb convertRect:titleLb.bounds toView:cell.contentView];
        CGFloat textW = [titleLb sizeThatFits:CGSizeMake(220, tr.size.height)].width;
        badge.frame = CGRectMake(tr.origin.x + MIN(tr.size.width, textW) + 4.0,
                                 tr.origin.y + (tr.size.height - 14.0) / 2.0, 15.0, 14.0);
        badge.hidden = NO;
    } else if (badge) {
        badge.hidden = YES;
    }
}

#pragma mark - 数据层置顶重排

+ (id)reorderGroupModels:(id)groups {
    if (THSXDisabled() || ![groups isKindOfClass:[NSArray class]]) return groups;
    NSArray *arr = (NSArray *)groups;
    NSArray<NSString *> *pins = [self pinnedNames];
    if (pins.count == 0 || arr.count < 2) return groups;

    NSMutableArray *pinnedObjs = [NSMutableArray array];
    NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
    for (NSString *pinName in pins) {
        for (NSUInteger i = 0; i < arr.count; i++) {
            if ([used containsIndex:i]) continue;
            NSString *n = THSXExtractNameFromModel(arr[i]);
            if (n.length && [n isEqualToString:pinName]) {
                [pinnedObjs addObject:arr[i]];
                [used addIndex:i];
            }
        }
    }
    if (pinnedObjs.count == 0) return groups;

    NSMutableArray *reordered = [NSMutableArray arrayWithCapacity:arr.count];
    [reordered addObjectsFromArray:pinnedObjs];
    for (NSUInteger i = 0; i < arr.count; i++) {
        if (![used containsIndex:i]) [reordered addObject:arr[i]];
    }
    return [groups isKindOfClass:[NSMutableArray class]] ? reordered : [reordered copy];
}

+ (id)reorderGroupsPayload:(id)groups forDrawerVC:(UIViewController *)vc {
    if (THSXDisabled() || !groups) return groups;
    if (vc) {
        objc_setAssociatedObject(vc, kDrawerLastPayloadKey, groups, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [self invalidateLayoutForDrawerVC:vc];
    }
    if (![groups isKindOfClass:[NSArray class]]) return groups;

    NSArray *arr = (NSArray *)groups;
    NSArray<NSString *> *pins = [self pinnedNames];
    NSMutableArray<NSString *> *extractedNames = [NSMutableArray arrayWithCapacity:arr.count];

    if (pins.count == 0 || arr.count < 2) {
        for (id obj in arr) {
            [extractedNames addObject:THSXExtractNameFromModel(obj) ?: @""];
        }
        if (vc) objc_setAssociatedObject(vc, kDrawerGroupNamesKey, [extractedNames copy], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return groups;
    }

    NSMutableArray *pinnedObjs = [NSMutableArray array];
    NSMutableArray *otherObjs = [NSMutableArray arrayWithCapacity:arr.count];

    // 先按 pin-groups.txt 顺序把命中的分组前置
    NSMutableIndexSet *used = [NSMutableIndexSet indexSet];
    for (NSString *pinName in pins) {
        for (NSUInteger i = 0; i < arr.count; i++) {
            if ([used containsIndex:i]) continue;
            NSString *n = THSXExtractNameFromModel(arr[i]);
            if (n.length && [n isEqualToString:pinName]) {
                [pinnedObjs addObject:arr[i]];
                [used addIndex:i];
            }
        }
    }
    for (NSUInteger i = 0; i < arr.count; i++) {
        if (![used containsIndex:i]) [otherObjs addObject:arr[i]];
    }

    NSMutableArray *reordered = [NSMutableArray arrayWithCapacity:arr.count];
    [reordered addObjectsFromArray:pinnedObjs];
    [reordered addObjectsFromArray:otherObjs];

    for (id obj in reordered) {
        [extractedNames addObject:THSXExtractNameFromModel(obj) ?: @""];
    }
    if (vc) objc_setAssociatedObject(vc, kDrawerGroupNamesKey, [extractedNames copy], OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    return [reordered copy];
}

#pragma mark - 自适应双列映射

+ (BOOL)isDrawerInEditMode:(UIViewController *)vc tableView:(UITableView *)tv {
    if (tv.isEditing) return YES;
    if (!vc) return NO;
    Ivar iv = class_getInstanceVariable([vc class], "editMode");
    if (iv) {
        ptrdiff_t off = ivar_getOffset(iv);
        BOOL em = *((BOOL *)((__bridge const void *)vc + off));
        if (em) return YES;
    }
    // 兜底：若 editModeTitleLabel 可见，说明正处于编辑态
    Ivar ivTitle = class_getInstanceVariable([vc class], "$__lazy_storage_$_editModeTitleLabel");
    if (ivTitle) {
        id lb = object_getIvar(vc, ivTitle);
        if ([lb isKindOfClass:[UIView class]] && !((UIView *)lb).hidden && ((UIView *)lb).alpha > 0.1 && ((UIView *)lb).window) {
            return YES;
        }
    }
    return NO;
}

+ (void)invalidateLayoutForDrawerVC:(UIViewController *)vc {
    if (!vc) return;
    objc_setAssociatedObject(vc, kDrawerRowMapsKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(vc, kDrawerOrigCountKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

+ (NSArray<NSArray<NSNumber *> *> *)rowMapForVC:(UIViewController *)vc section:(NSInteger)section {
    NSMutableDictionary *maps = objc_getAssociatedObject(vc, kDrawerRowMapsKey);
    return maps[@(section)];
}

+ (NSInteger)visualRowCountForDrawerVC:(UIViewController *)vc
                             tableView:(UITableView *)tv
                               section:(NSInteger)section
                             origCount:(NSInteger)origCount {
    if (![self isTwoColumnEnabled] || origCount < 2 || [self isDrawerInEditMode:vc tableView:tv]) {
        NSMutableDictionary *maps = objc_getAssociatedObject(vc, kDrawerRowMapsKey);
        [maps removeObjectForKey:@(section)];
        return origCount;
    }

    // 只对包含 ≥2 行的分组区做双列（避开「我的关注」等单行区）
    NSMutableDictionary *maps = objc_getAssociatedObject(vc, kDrawerRowMapsKey);
    if (!maps) {
        maps = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(vc, kDrawerRowMapsKey, maps, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSMutableDictionary *counts = objc_getAssociatedObject(vc, kDrawerOrigCountKey);
    if (!counts) {
        counts = [NSMutableDictionary dictionary];
        objc_setAssociatedObject(vc, kDrawerOrigCountKey, counts, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    NSNumber *prevCnt = counts[@(section)];
    NSArray *existing = maps[@(section)];
    if (existing && prevCnt && prevCnt.integerValue == origCount) {
        return (NSInteger)existing.count;
    }

    NSArray<NSString *> *names = objc_getAssociatedObject(vc, kDrawerGroupNamesKey);
    BOOL hasMatchingNames = (names && (NSInteger)names.count == origCount);

    NSMutableArray<NSArray<NSNumber *> *> *rows = [NSMutableArray array];
    NSInteger i = 0;
    while (i < origCount) {
        BOOL canPairCur = !hasMatchingNames || THSXNameFitsHalfCard(names[(NSUInteger)i]);
        if (canPairCur && i + 1 < origCount) {
            BOOL canPairNext = !hasMatchingNames || THSXNameFitsHalfCard(names[(NSUInteger)(i + 1)]);
            if (canPairNext) {
                [rows addObject:@[@(i), @(i + 1)]];
                i += 2;
                continue;
            }
        }
        [rows addObject:@[@(i)]];
        i += 1;
    }

    maps[@(section)] = [rows copy];
    counts[@(section)] = @(origCount);
    objc_setAssociatedObject(vc, kDrawerActiveSectionKey, @(section), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return (NSInteger)rows.count;
}

+ (void)configureCard:(THSXDrawerCardButton *)card
             fromCell:(UITableViewCell *)srcCell
               origIP:(NSIndexPath *)origIP
                 dark:(BOOL)dark
          selectBlock:(void (^)(NSIndexPath *origIP))selectBlock
             drawerVC:(UIViewController *)vc {
    UILabel *titleLb = THSXFindTitleLabelInCell(srcCell);
    UILabel *riseLb = THSXFindRiseLabelInCell(srcCell, titleLb);
    NSString *name = [titleLb.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    NSString *pct = [riseLb.text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    BOOL selected = THSXCellIsSelectedGroup(srcCell);
    BOOL pinned = [self isPinned:name];

    card.origIndexPath = origIP;
    card.nameLabel.text = name;
    card.nameLabel.textColor = titleLb.textColor ?: (dark ? [UIColor whiteColor] : [UIColor blackColor]);
    card.pctLabel.text = pct;
    card.pctLabel.textColor = riseLb.textColor ?: (dark ? [UIColor lightGrayColor] : [UIColor darkGrayColor]);
    card.pinBadge.hidden = !pinned;

    if (selected) {
        card.backgroundColor = dark ? [UIColor colorWithRed:0.25 green:0.11 blue:0.12 alpha:1.0]
                                    : [UIColor colorWithRed:1.0 green:0.92 blue:0.92 alpha:1.0];
    } else {
        card.backgroundColor = dark ? [UIColor colorWithWhite:0.13 alpha:1.0]
                                    : [UIColor colorWithWhite:0.95 alpha:1.0];
    }

    card.onTap = ^(NSIndexPath *ip) {
        if (!selectBlock || !ip) return;
        gBypassSelectHook = YES;
        selectBlock(ip);
        gBypassSelectHook = NO;
    };
    __weak UIViewController *weakVC = vc;
    card.onLongPress = ^(UILongPressGestureRecognizer *g) {
        UIViewController *strongVC = weakVC;
        if (!strongVC) return;
        // 长按任意双列卡片 -> 触发抽屉原生进入编辑态
        SEL selLP = NSSelectorFromString(@"handleWithLongPressGesture:");
        if ([strongVC respondsToSelector:selLP]) {
            ((void (*)(id, SEL, id))objc_msgSend)(strongVC, selLP, g);
        }
    };
    [card setNeedsLayout];
}

+ (UITableViewCell *)cellForDrawerVC:(UIViewController *)vc
                           tableView:(UITableView *)tv
                           indexPath:(NSIndexPath *)visualIP
                           origBlock:(UITableViewCell *(^)(NSIndexPath *origIP))origCellBlock
                         selectBlock:(void (^)(NSIndexPath *origIP))selectBlock {
    NSArray<NSArray<NSNumber *> *> *map = [self rowMapForVC:vc section:visualIP.section];
    if (!map || visualIP.row >= (NSInteger)map.count || [self isDrawerInEditMode:vc tableView:tv]) {
        UITableViewCell *c = origCellBlock(visualIP);
        [self layoutEditableCell:c];
        return c;
    }

    NSArray<NSNumber *> *pair = map[(NSUInteger)visualIP.row];
    if (pair.count == 1) {
        NSIndexPath *origIP = [NSIndexPath indexPathForRow:pair[0].integerValue inSection:visualIP.section];
        UITableViewCell *c = origCellBlock(origIP);
        [self layoutEditableCell:c];
        return c;
    }

    NSIndexPath *leftIP = [NSIndexPath indexPathForRow:pair[0].integerValue inSection:visualIP.section];
    NSIndexPath *rightIP = [NSIndexPath indexPathForRow:pair[1].integerValue inSection:visualIP.section];

    UITableViewCell *leftSrc = origCellBlock(leftIP);
    // 安全守卫：若这个 section 并不是自选/动态分组行（例如固定区/关注区），退回原生单列
    NSString *clsName = NSStringFromClass([leftSrc class]);
    if (![clsName containsString:@"SelfSelectedGroup"] && ![clsName containsString:@"DynamicMode"]) {
        [self layoutEditableCell:leftSrc];
        return leftSrc;
    }

    UITableViewCell *rightSrc = origCellBlock(rightIP);
    BOOL dark = THSXIsDarkView(tv);

    static NSString *const kPairReuse = @"THSXDrawerPairCell";
    THSXDrawerPairCell *pairCell = [tv dequeueReusableCellWithIdentifier:kPairReuse];
    if (!pairCell) {
        pairCell = [[THSXDrawerPairCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:kPairReuse];
    }

    [self configureCard:pairCell.leftCard fromCell:leftSrc origIP:leftIP dark:dark selectBlock:selectBlock drawerVC:vc];
    [self configureCard:pairCell.rightCard fromCell:rightSrc origIP:rightIP dark:dark selectBlock:selectBlock drawerVC:vc];
    return pairCell;
}

+ (CGFloat)heightForDrawerVC:(UIViewController *)vc
                   tableView:(UITableView *)tv
                   indexPath:(NSIndexPath *)visualIP
                  origHeight:(CGFloat (^)(NSIndexPath *origIP))origHeightBlock {
    NSArray<NSArray<NSNumber *> *> *map = [self rowMapForVC:vc section:visualIP.section];
    if (!map || visualIP.row >= (NSInteger)map.count || [self isDrawerInEditMode:vc tableView:tv]) {
        return origHeightBlock(visualIP);
    }
    NSArray<NSNumber *> *pair = map[(NSUInteger)visualIP.row];
    if (pair.count == 2) return 44.0;
    NSIndexPath *origIP = [NSIndexPath indexPathForRow:pair[0].integerValue inSection:visualIP.section];
    return origHeightBlock(origIP);
}

+ (BOOL)handleDidSelectForDrawerVC:(UIViewController *)vc
                         tableView:(UITableView *)tv
                         indexPath:(NSIndexPath *)visualIP
                       selectBlock:(void (^)(NSIndexPath *origIP))selectBlock {
    if (gBypassSelectHook) return NO;
    NSArray<NSArray<NSNumber *> *> *map = [self rowMapForVC:vc section:visualIP.section];
    if (!map || visualIP.row >= (NSInteger)map.count || [self isDrawerInEditMode:vc tableView:tv]) {
        return NO;
    }
    NSArray<NSNumber *> *pair = map[(NSUInteger)visualIP.row];
    if (pair.count == 2) {
        // 双列点击已由卡片内部 UIControl 精准转发，这里忽略整行点击
        return YES;
    }
    NSIndexPath *origIP = [NSIndexPath indexPathForRow:pair[0].integerValue inSection:visualIP.section];
    if (selectBlock) selectBlock(origIP);
    return YES;
}

@end
