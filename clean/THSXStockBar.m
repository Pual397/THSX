//
//  THSXStockBar.m
//  股票详情页底部操作栏改造：社区 -> 笔记 / 条件单
//

#import "THSXStockBar.h"
#import "THSXCore.h"
#import <objc/message.h>
#import <objc/runtime.h>

static __weak id gPanelHandler = nil;       // HXStockDetailBottomMenuOperationPanelHandler
static __weak id gFunctionPanel = nil;      // HXFenshiKlineNewOperationPanel
static NSMutableDictionary<NSString *, id> *gFunctionItems = nil;
static dispatch_source_t gBarTimer = nil;
static const void *kNoteCellKey = &kNoteCellKey;

@implementation THSXStockBar

#pragma mark - 外部注入

+ (void)setHandler:(id)handler {
    if (!handler) return;
    gPanelHandler = handler;
}

+ (void)cachePanel:(id)panel {
    if (!panel) return;
    gFunctionPanel = panel;

    id items = nil;
    @try { items = [panel valueForKey:@"allFunctionsItems"]; } @catch (NSException *e) {}
    if (![items isKindOfClass:[NSArray class]]) return;

    if (!gFunctionItems) gFunctionItems = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (id item in (NSArray *)items) {
        NSString *name = nil;
        @try { name = [item valueForKey:@"name"]; } @catch (NSException *e) {}
        if (![name isKindOfClass:[NSString class]] || name.length == 0) continue;
        gFunctionItems[name] = item;
        [names addObject:name];
    }
    if (names.count) {
        THSXLog(@"STOCK 功能条目缓存 %lu 个：%@", (unsigned long)names.count,
                [names componentsJoinedByString:@"/"]);
    }
}

#pragma mark - 查找

static UIButton *THSXFindButtonWithTitle(UIView *root, NSString *title, NSInteger depth) {
    if (!root || depth > 26) return nil;
    if ([root isKindOfClass:[UIButton class]]) {
        NSString *t = ((UIButton *)root).titleLabel.text;
        if (t.length && [t isEqualToString:title]) return (UIButton *)root;
    }
    for (UIView *sub in root.subviews) {
        UIButton *r = THSXFindButtonWithTitle(sub, title, depth + 1);
        if (r) return r;
    }
    return nil;
}

static UIView *THSXFirstSubviewOfClass(UIView *view, NSString *nameFragment) {
    for (UIView *sub in view.subviews) {
        if ([THSXNameOf(sub) containsString:nameFragment]) return sub;
    }
    return nil;
}

#pragma mark - 构造新格子

+ (UIView *)makeCellWithTitle:(NSString *)title
                     iconName:(NSString *)iconName
                       action:(SEL)action
                        width:(CGFloat)width {
    UIView *cell = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, 44)];

    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake((width - 44) / 2.0, 0, 44, 44);
    button.backgroundColor = [UIColor clearColor];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [cell addSubview:button];

    UIImageView *icon = [[UIImageView alloc] initWithFrame:CGRectMake((width - 20) / 2.0, 5, 20, 20)];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.userInteractionEnabled = NO;
    if (@available(iOS 13.0, *)) {
        icon.image = [UIImage systemImageNamed:iconName];
        icon.tintColor = [UIColor colorWithWhite:0.92 alpha:1];
    }
    [cell addSubview:icon];

    UILabel *label = [[UILabel alloc] initWithFrame:CGRectMake(0, 28, width, 14)];
    label.text = title;
    label.textAlignment = NSTextAlignmentCenter;
    label.font = [UIFont systemFontOfSize:10];
    label.textColor = [UIColor colorWithWhite:0.92 alpha:1];
    label.userInteractionEnabled = NO;
    [cell addSubview:label];

    return cell;
}

#pragma mark - 改造

+ (void)startWatching {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gBarTimer) return;
            gBarTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            dispatch_source_set_timer(gBarTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                                      (uint64_t)(1.2 * NSEC_PER_SEC),
                                      (uint64_t)(0.3 * NSEC_PER_SEC));
            dispatch_source_set_event_handler(gBarTimer, ^{
                [self ensureBar];
            });
            dispatch_resume(gBarTimer);
            [self ensureBar];
        });
    });
}

+ (void)ensureBar {
    UIWindow *key = THSXKeyWindow();
    if (!key) return;

    UIButton *community = THSXFindButtonWithTitle(key, @"社区", 0);
    if (!community) return;

    UIView *cell = community.superview;                 // [90,0 90x44]
    UIView *row = cell.superview;                       // [70,0 360x44]
    if (!cell || !row) return;

    // 幂等：已经改造过就直接调整布局
    if (objc_getAssociatedObject(row, kNoteCellKey)) {
        [self layoutRow:row];
        return;
    }

    NSMutableArray<UIView *> *cells = [NSMutableArray array];
    for (UIView *sub in row.subviews) [cells addObject:sub];

    // 社区格子隐藏（保留以便恢复）
    cell.hidden = YES;

    // 新增 笔记 / 条件单 两个格子
    CGFloat width = 72;
    UIView *noteCell = [self makeCellWithTitle:@"笔记"
                                      iconName:@"note.text"
                                        action:@selector(onNoteTap)
                                         width:width];
    UIView *condCell = [self makeCellWithTitle:@"条件单"
                                      iconName:@"bell.badge"
                                        action:@selector(onConditionTap)
                                         width:width];
    [row addSubview:noteCell];
    [row addSubview:condCell];

    objc_setAssociatedObject(row, kNoteCellKey, @{@"note": noteCell, @"cond": condCell},
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    [self layoutRow:row];
    THSXLog(@"STOCK 详情页底栏已改造：社区隐藏，加入 笔记/条件单");
}

+ (void)layoutRow:(UIView *)row {
    NSDictionary *extra = objc_getAssociatedObject(row, kNoteCellKey);
    UIView *noteCell = extra[@"note"];
    UIView *condCell = extra[@"cond"];
    if (!noteCell || !condCell) return;

    NSMutableArray<UIView *> *visible = [NSMutableArray array];
    for (UIView *sub in row.subviews) {
        if (sub.hidden) continue;
        if (sub == noteCell || sub == condCell) continue;
        // 只保留真正的格子（44 高、宽度 ≥ 40）
        if (sub.bounds.size.height < 40 || sub.bounds.size.height > 48) continue;
        if (sub.bounds.size.width < 40) continue;
        [visible addObject:sub];
    }
    // 顺序：下单、笔记、条件单、删自选、功能
    // 原始顺序里 下单 在最前，功能 在最后，其余插入中间
    NSMutableArray<UIView *> *ordered = [NSMutableArray array];
    if (visible.count >= 1) [ordered addObject:visible[0]];      // 下单
    [ordered addObject:noteCell];
    [ordered addObject:condCell];
    for (NSUInteger i = 1; i < visible.count; i++) [ordered addObject:visible[i]];

    CGFloat rowW = row.bounds.size.width > 10 ? row.bounds.size.width : 360;
    CGFloat cellW = rowW / (CGFloat)ordered.count;
    for (NSUInteger i = 0; i < ordered.count; i++) {
        UIView *c = ordered[i];
        c.frame = CGRectMake(cellW * i, 0, cellW, 44);
        // 让格子内部按钮跟着居中
        for (UIView *sub in c.subviews) {
            if ([sub isKindOfClass:[UIButton class]] && sub.bounds.size.width <= 60) {
                sub.frame = CGRectMake((cellW - sub.bounds.size.width) / 2.0, sub.frame.origin.y,
                                       sub.bounds.size.width, sub.bounds.size.height);
            }
        }
    }
}

#pragma mark - 动作

+ (void)onNoteTap {
    if (!gPanelHandler) {
        THSXLog(@"STOCK 笔记：handler 尚未就绪");
        return;
    }
    SEL sel = NSSelectorFromString(@"gotoNotePage");
    if (![gPanelHandler respondsToSelector:sel]) {
        THSXLog(@"STOCK 笔记：handler 没有 gotoNotePage");
        return;
    }
    void (*fn)(id, SEL) = (void (*)(id, SEL))objc_msgSend;
    fn(gPanelHandler, sel);
    THSXLog(@"STOCK 已打开笔记");
}

+ (void)onConditionTap {
    if (!gPanelHandler) {
        THSXLog(@"STOCK 条件单：handler 尚未就绪");
        return;
    }
    id item = gFunctionItems[@"条件单"];
    if (!item) item = gFunctionItems[@"条件单设置"];
    if (item) {
        [self replayItem:item];
        return;
    }

    // 没有缓存：打开一次「功能」面板，让它把条目缓存起来，再回放
    THSXLog(@"STOCK 条件单：暂无缓存，先打开功能面板");
    UIWindow *key = THSXKeyWindow();
    UIButton *more = key ? (UIButton *)THSXFirstSubviewOfClass(key, @"HFKMoreToolBarItem") : nil;
    if (!more) {
        // 逐层找
        UIView *found = [self findViewNamed:@"HFKMoreToolBarItem" in:key depth:0];
        if ([found isKindOfClass:[UIButton class]]) more = (UIButton *)found;
    }
    if (!more) {
        THSXLog(@"STOCK 条件单：找不到功能按钮");
        return;
    }
    [more sendActionsForControlEvents:UIControlEventTouchUpInside];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        id cached = gFunctionItems[@"条件单"];
        if (cached) {
            [self replayItem:cached];
        } else {
            THSXLog(@"STOCK 条件单：面板里没找到该条目（已有：%@）",
                    [[gFunctionItems allKeys] componentsJoinedByString:@"/"]);
        }
        if (gFunctionPanel && [gFunctionPanel respondsToSelector:@selector(dismissViewControllerAnimated:completion:)]) {
            [gFunctionPanel dismissViewControllerAnimated:YES completion:nil];
        }
    });
}

+ (void)replayItem:(id)item {
    SEL sel = NSSelectorFromString(@"doActionWithFunctionItem:");
    if (![gPanelHandler respondsToSelector:sel]) {
        THSXLog(@"STOCK 条件单：handler 没有 doActionWithFunctionItem:");
        return;
    }
    void (*fn)(id, SEL, id) = (void (*)(id, SEL, id))objc_msgSend;
    fn(gPanelHandler, sel, item);
    THSXLog(@"STOCK 已打开条件单");
}

+ (UIView *)findViewNamed:(NSString *)fragment in:(UIView *)root depth:(NSInteger)depth {
    if (!root || depth > 30) return nil;
    if ([THSXNameOf(root) containsString:fragment]) return root;
    for (UIView *sub in root.subviews) {
        UIView *r = [self findViewNamed:fragment in:sub depth:depth + 1];
        if (r) return r;
    }
    return nil;
}

@end
