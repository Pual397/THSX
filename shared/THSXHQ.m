//
//  THSXHQ.m
//  行情页清理
//
//  1.10.0 起的分工（实测结论）：
//  · 功能宫格（选股 / 打新日历 / ETF基金 …）是 **纯 H5 DOM**，由 THSXWeb 注入 JS 删掉 —— 已生效。
//  · 「收盘点评 / 午评」那张卡是 **原生 DSL 组件** HXHQMarketEssentials.MarketEssentialsDSL，
//    挂在 DSLRender 的 Flex 里。实测：hook 它的 -sizeThatFits: 返回 0 **无效**，说明高度不是视图测量出来的，
//    而是写在下发的 DSL JSON 节点里。所以 1.10.0 改从**数据层**下手：拦 NSJSONSerialization，
//    把 "Essentials" 组件节点从 JSON 里摘掉，DSL 从根上不渲染它，布局自然塌陷、不留白。
//  · 视图层的 hide / 高度压 0 只作兜底（JSON 没拦到时至少不画内容）。
//
//  安全边界：所有 hook 只做「返回 0 / NO / 隐藏 / 不请求」，
//  最坏结果是「没变化」，不会崩、不会改数据结构。
//

#import "THSXHQ.h"
#import "THSXCore.h"
#import "THSXWeb.h"
#import <objc/runtime.h>

static dispatch_source_t gHQTimer = nil;
static BOOL gHooksInstalled = NO;
static NSMutableArray<NSString *> *gInstallNotes = nil;
static BOOL gReviewHooked = NO, gFuncModuleHooked = NO, gFuncViewHooked = NO, gEssentialsHooked = NO;
static BOOL gJSONHooked = NO, gEssentialsLayoutHooked = NO;
static NSInteger gJSONStripCount = 0, gEssentialsLayoutCalls = 0, gEssentialsSizeCalls = 0;
static NSString *gJSONStripNote = nil;

/// Swift 类在运行时的名字是 _TtC20HXHQMarketEssentials20MarketEssentialsDSL，
/// NSClassFromString(@"HXHQMarketEssentials.MarketEssentialsDSL") 拿不到，只能按后缀扫。
static Class THSXClassBySuffix(NSString *suffix) {
    static NSArray<NSString *> *cache = nil;
    static NSMutableDictionary<NSString *, NSString *> *map = nil;
    if (!cache) {
        NSMutableArray<NSString *> *arr = [NSMutableArray array];
        int count = objc_getClassList(NULL, 0);
        if (count > 0) {
            Class *classes = (__unsafe_unretained Class *)malloc(sizeof(Class) * (size_t)count);
            if (classes) {
                count = objc_getClassList(classes, count);
                for (int i = 0; i < count; i++) {
                    const char *n = class_getName(classes[i]);
                    if (!n) continue;
                    NSString *s = [NSString stringWithUTF8String:n];
                    if (s.length) [arr addObject:s];
                }
                free(classes);
            }
        }
        cache = [arr copy];
        map = [NSMutableDictionary dictionary];
    }
    if (!suffix.length) return Nil;
    NSString *hit = map[suffix];
    if (hit) return NSClassFromString(hit);
    for (NSString *name in cache) {
        if ([name hasSuffix:suffix]) { map[suffix] = name; return NSClassFromString(name); }
    }
    return Nil;
}

static void THSXHQNote(NSString *s) {
    if (!gInstallNotes) gInstallNotes = [NSMutableArray array];
    if (s) [gInstallNotes addObject:s];
}

#pragma mark - 配置

static NSString *THSXHQConfigPath(void) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    NSString *dir = [doc stringByAppendingPathComponent:@"THSX"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return [dir stringByAppendingPathComponent:@"hq-clean.txt"];
}

static NSArray<NSString *> *gTokens = nil;
static NSTimeInterval gTokensAt = 0;

static void THSXHQResetTokenCache(void) {
    gTokens = nil;
    gTokensAt = 0;
}

@implementation THSXHQ

+ (NSArray<NSString *> *)cleanTokens {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (gTokens && now - gTokensAt < 2.0) return gTokens;

    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *path = THSXHQConfigPath();
    NSString *content = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (content == nil) {
        // 没配过 -> 默认两块都清
        [out addObject:@"review"];
        [out addObject:@"functions"];
    } else {
        for (NSString *line in [content componentsSeparatedByString:@"\n"]) {
            NSString *t = [line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
            t = t.lowercaseString;
            if (!t.length || [t hasPrefix:@"#"]) continue;
            if ([t isEqualToString:@"off"] || [t isEqualToString:@"none"] || [t isEqualToString:@"0"]) continue;
            if (![out containsObject:t]) [out addObject:t];
        }
    }
    gTokens = [out copy];
    gTokensAt = now;
    return gTokens;
}

+ (BOOL)shouldClean:(NSString *)block {
    if (!block.length) return NO;
    return [[self cleanTokens] containsObject:block.lowercaseString];
}

+ (BOOL)anyCleanEnabled {
    return [self cleanTokens].count > 0;
}

+ (void)setCleanEnabled:(BOOL)on {
    NSString *text = on ? @"# 行情页要清理的块：review=收盘点评卡片，functions=功能宫格\nreview\nfunctions\n"
                        : @"# 空 = 行情页保持原样\n";
    [text writeToFile:THSXHQConfigPath() atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    THSXHQResetTokenCache();
    THSXLog(@"HQ 清理开关 -> %@", on ? @"开" : @"关");
}

#pragma mark - hook 小工具

/// 这个方法是否是 cls **自己**实现的？如果只是从父类继承来，Method 指针会与父类的完全相同。
/// 教训（1.10.0 崩机）：给 Swift 类挂它没重写的 -layoutSubviews 时，class_getInstanceMethod 拿到的是
/// UIView 的那个 Method，method_setImplementation 等于**全局替换了 UIView 的 layoutSubviews** ——
/// 全 App 每个视图都进钩子，钩子里又改 frame，布局无限递归 → 一启动就崩。
static BOOL THSXMethodIsOwn(Class cls, SEL sel) {
    if (!cls) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    Class super = class_getSuperclass(cls);
    Method sm = super ? class_getInstanceMethod(super, sel) : NULL;
    return m != sm;
}

static void THSXHQSwap(Class cls, NSString *selName, IMP newImp, IMP *outOrig) {
    if (!cls) return;
    SEL sel = NSSelectorFromString(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        THSXLog(@"HQ 跳过（类里没有这个方法）%@ -%@", NSStringFromClass(cls), selName);
        THSXHQNote([NSString stringWithFormat:@"  缺少方法 %@ -%@", NSStringFromClass(cls), selName]);
        return;
    }
    if (!THSXMethodIsOwn(cls, sel)) {
        // 继承来的方法绝不 replace，否则会污染父类（尤其 UIView）——直接放弃这个 hook
        THSXLog(@"HQ 放弃（方法继承自父类，替换会污染全局）%@ -%@", NSStringFromClass(cls), selName);
        THSXHQNote([NSString stringWithFormat:@"  跳过 %@ -%@（继承自父类）",
                    NSStringFromClass(cls), selName]);
        return;
    }
    if (outOrig) *outOrig = method_getImplementation(m);
    method_setImplementation(m, newImp);
}

/// 只给 cls 加一层覆写（父类不受影响）；cls 自己已有实现时退化为普通 swap
static BOOL THSXHQAddOverride(Class cls, NSString *selName, IMP newImp, IMP *outOrig) {
    if (!cls) return NO;
    SEL sel = NSSelectorFromString(selName);
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        THSXHQNote([NSString stringWithFormat:@"  缺少方法 %@ -%@", NSStringFromClass(cls), selName]);
        return NO;
    }
    if (THSXMethodIsOwn(cls, sel)) {
        if (outOrig) *outOrig = method_getImplementation(m);
        method_setImplementation(m, newImp);
        return YES;
    }
    IMP inherited = class_getMethodImplementation(cls, sel);   // 父类的真实实现
    if (class_addMethod(cls, sel, newImp, method_getTypeEncoding(m))) {
        if (outOrig) *outOrig = inherited;
        return YES;
    }
    return NO;
}

static void THSXHideIfNeeded(UIView *view) {
    if (!view || view.hidden) return;
    view.hidden = YES;
}

#pragma mark - 收盘点评卡片（HXHQMarketReviewCard）

static double (*gOrigReviewHeight)(id, SEL);
static CGSize (*gOrigReviewSizeThatFits)(id, SEL, CGSize);
static BOOL (*gOrigReviewNeedComment)(id, SEL);
static BOOL (*gOrigReviewNeedReview)(id, SEL);
static void (*gOrigReviewSetupUI)(id, SEL);
static void (*gOrigReviewUpdateViews)(id, SEL);
static void (*gOrigReviewPageAppeared)(id, SEL);
static void (*gOrigReviewRequestComment)(id, SEL);

static double HK_ReviewHeight(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"review"]) return 0.0;
    return gOrigReviewHeight ? gOrigReviewHeight(self, _cmd) : 0.0;
}

static CGSize HK_ReviewSizeThatFits(id self, SEL _cmd, CGSize size) {
    if ([THSXHQ shouldClean:@"review"]) return CGSizeMake(size.width, 0.0);
    if (gOrigReviewSizeThatFits) return gOrigReviewSizeThatFits(self, _cmd, size);
    return size;
}

static BOOL HK_ReviewNeedComment(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"review"]) return NO;
    return gOrigReviewNeedComment ? gOrigReviewNeedComment(self, _cmd) : NO;
}

static BOOL HK_ReviewNeedReview(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"review"]) return NO;
    return gOrigReviewNeedReview ? gOrigReviewNeedReview(self, _cmd) : NO;
}

static void HK_ReviewSetupUI(id self, SEL _cmd) {
    if (gOrigReviewSetupUI) gOrigReviewSetupUI(self, _cmd);
    if ([THSXHQ shouldClean:@"review"]) THSXHideIfNeeded((UIView *)self);
}

static void HK_ReviewUpdateViews(id self, SEL _cmd) {
    if (gOrigReviewUpdateViews) gOrigReviewUpdateViews(self, _cmd);
    if ([THSXHQ shouldClean:@"review"]) THSXHideIfNeeded((UIView *)self);
}

static void HK_ReviewPageAppeared(id self, SEL _cmd) {
    if (gOrigReviewPageAppeared) gOrigReviewPageAppeared(self, _cmd);
    if ([THSXHQ shouldClean:@"review"]) THSXHideIfNeeded((UIView *)self);
}

static void HK_ReviewRequestComment(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"review"]) return;   // 不拉数据，卡片保持空
    if (gOrigReviewRequestComment) gOrigReviewRequestComment(self, _cmd);
}

#pragma mark - 功能宫格（HXHQHUFunctionsModule / HXHQHUFunctionsView）

static double (*gOrigFuncModuleHeight)(id, SEL);
static id (*gOrigFuncModuleCell)(id, SEL);
static void (*gOrigFuncModuleStartRequest)(id, SEL);
static double (*gOrigFuncViewHeight)(id, SEL);
static void (*gOrigFuncViewLayout)(id, SEL);

static double HK_FuncModuleHeight(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"functions"]) return 0.0;
    return gOrigFuncModuleHeight ? gOrigFuncModuleHeight(self, _cmd) : 0.0;
}

static id HK_FuncModuleCell(id self, SEL _cmd) {
    id cell = gOrigFuncModuleCell ? gOrigFuncModuleCell(self, _cmd) : nil;
    if ([THSXHQ shouldClean:@"functions"] && [cell isKindOfClass:[UIView class]]) {
        THSXHideIfNeeded((UIView *)cell);
    }
    return cell;
}

static void HK_FuncModuleStartRequest(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"functions"]) return;   // 不拉宫格数据
    if (gOrigFuncModuleStartRequest) gOrigFuncModuleStartRequest(self, _cmd);
}

static double HK_FuncViewHeight(id self, SEL _cmd) {
    if ([THSXHQ shouldClean:@"functions"]) return 0.0;
    return gOrigFuncViewHeight ? gOrigFuncViewHeight(self, _cmd) : 0.0;
}

static void HK_FuncViewLayout(id self, SEL _cmd) {
    if (gOrigFuncViewLayout) gOrigFuncViewLayout(self, _cmd);
    if ([THSXHQ shouldClean:@"functions"]) THSXHideIfNeeded((UIView *)self);
}

#pragma mark - 收盘点评卡（Swift：HXHQMarketEssentials.MarketEssentialsDSL）

static CGSize (*gOrigEssentialsSize)(id, SEL, CGSize);

static CGSize HK_EssentialsSize(id self, SEL _cmd, CGSize size) {
    gEssentialsSizeCalls++;
    if ([THSXHQ shouldClean:@"review"]) {
        CGSize z = CGSizeMake(size.width, 0.0);
        return z;
    }
    return gOrigEssentialsSize ? gOrigEssentialsSize(self, _cmd, size) : size;
}

static void (*gOrigEssentialsLayout)(id, SEL);
static BOOL gEssentialsZeroLogged = NO;

static void HK_EssentialsLayout(id self, SEL _cmd) {
    if (gOrigEssentialsLayout) gOrigEssentialsLayout(self, _cmd);
    gEssentialsLayoutCalls++;
    if (![THSXHQ shouldClean:@"review"]) return;
    UIView *v = (UIView *)self;
    // 双保险：万一钩子被挂到别处，也不能碰别人的视图
    if (![NSStringFromClass([v class]) hasSuffix:@"MarketEssentialsDSL"]) return;
    // 只隐藏，绝不在这里改 frame —— layoutSubviews 里改 frame 会触发下一轮布局
    if (!v.hidden) v.hidden = YES;
}

#pragma mark - DSL 数据层：把 Essentials 节点从下发的 JSON 里剔掉（唯一能真正塌陷布局的办法）

/// 判定：0=无关；2=确实是组件节点（类型类键值里含 Essentials）；1=只含该字符串但缺类型键（只取证、不删）
static NSInteger THSXDictEssentialsLevel(id obj) {
    if (![obj isKindOfClass:[NSDictionary class]]) return 0;
    NSDictionary *d = (NSDictionary *)obj;
    BOOL found = NO;
    for (id k in d) {
        id v = d[k];
        if ([v isKindOfClass:[NSString class]] &&
            [(NSString *)v rangeOfString:@"Essentials"].location != NSNotFound) { found = YES; break; }
    }
    if (!found) return 0;
    NSArray<NSString *> *typeKeys = @[@"type", @"name", @"component", @"componentType",
                                      @"widgetType", @"nodeType", @"template", @"templateType",
                                      @"class", @"cls", @"viewType", @"elementType", @"styleType"];
    for (NSString *tk in typeKeys) {
        id v = d[tk];
        if ([v isKindOfClass:[NSString class]] &&
            [(NSString *)v rangeOfString:@"Essentials"].location != NSNotFound) return 2;
    }
    return 1;
}

/// 递归重建：命中即返回 nil（丢弃该节点）；调用前已确认整包含 "Essentials"，所以整份重建没问题
static id THSXStripWalk(id obj, NSInteger *removed, NSMutableString *ev, NSString *path) {
    if ([obj isKindOfClass:[NSArray class]]) {
        NSArray *arr = (NSArray *)obj;
        NSInteger before = *removed;
        NSMutableArray *out = [NSMutableArray arrayWithCapacity:arr.count];
        for (NSUInteger i = 0; i < arr.count; i++) {
            NSString *sub = [NSString stringWithFormat:@"%@[%lu]", path ?: @"", (unsigned long)i];
            id nv = THSXStripWalk(arr[i], removed, ev, sub);
            if (nv) [out addObject:nv];
        }
        if (*removed != before && ev.length < 2600) {
            [ev appendFormat:@"  父数组(路径 %@, 剩 %lu 项): %.600@\n",
             path ?: @"?", (unsigned long)out.count, out];
        }
        return out;
    }
    if ([obj isKindOfClass:[NSDictionary class]]) {
        NSInteger level = THSXDictEssentialsLevel(obj);
        if (level == 2) {
            (*removed)++;
            if (ev.length < 1600) {
                NSArray *keys = [[(NSDictionary *)obj allKeys] sortedArrayUsingSelector:@selector(compare:)];
                [ev appendFormat:@"命中路径: %@\n  节点键: %@\n  片段: %.500@\n",
                 path ?: @"?", [keys componentsJoinedByString:@","], obj];
            }
            return nil;
        }
        if (level == 1 && ev.length < 1200) {
            NSArray *keys = [[(NSDictionary *)obj allKeys] sortedArrayUsingSelector:@selector(compare:)];
            [ev appendFormat:@"[仅取证] 路径 %@ 含 Essentials 但没有类型键，未删。键: %@\n",
             path ?: @"?", [keys componentsJoinedByString:@","]];
        }
        NSInteger before = *removed;
        NSMutableDictionary *out = [NSMutableDictionary dictionaryWithCapacity:[(NSDictionary *)obj count]];
        for (id k in (NSDictionary *)obj) {
            id nv = THSXStripWalk([(NSDictionary *)obj objectForKey:k], removed, ev,
                                  [NSString stringWithFormat:@"%@.%@", path ?: @"", k]);
            if (nv) out[k] = nv;
        }
        if (*removed != before && ev.length < 2600) {
            [ev appendFormat:@"  父节点(路径 %@): %.700@\n", path ?: @"?", out];
        }
        // 关键：子节点摘掉后，外层 flex 容器还留着 style.height(=97+4+12=113)/padding，
        // 页面会留一块 113pt 的空白。空 flex 没有任何内容，整节点丢弃即可彻底塌陷。
        if (*removed != before) {
            id ch = out[@"children"];
            id tp = out[@"type"];
            if ([ch isKindOfClass:[NSArray class]] && [(NSArray *)ch count] == 0 &&
                [tp isKindOfClass:[NSString class]] && [(NSString *)tp isEqualToString:@"flex"]) {
                if (ev.length < 3200) {
                    [ev appendFormat:@"  塌陷空 flex: %@ 原 style=%@ 原 props=%@\n",
                     path ?: @"?", out[@"style"], out[@"props"]];
                }
                (*removed)++;
                return nil;
            }
        }
        return out;
    }
    return obj;
}

static void THSXHQWriteStripNote(NSString *text) {
    if (!text.length) return;
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) return;
    NSString *dir = [doc stringByAppendingPathComponent:@"THSX"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    [text writeToFile:[dir stringByAppendingPathComponent:@"dsl-strip.txt"]
           atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

static id (*gOrigJSONParse)(id, SEL, NSData *, NSUInteger, NSError **);

/// +[NSJSONSerialization JSONObjectWithData:options:error:]
/// 只做一件事：请求里含 "Essentials" 的 JSON，把该节点摘掉，让 DSL 从根上不渲染这张卡。
static id HK_JSONParse(id self, SEL _cmd, NSData *data, NSUInteger opt, NSError **err) {
    id obj = gOrigJSONParse ? gOrigJSONParse(self, _cmd, data, opt, err) : nil;
    if (!obj) return obj;
    if (gJSONStripCount > 20) return obj;          // 防御：万一某个高频 JSON 反复命中，不要让重建拖慢 App
    if (![THSXHQ shouldClean:@"review"]) return obj;
    if (data.length < 32 || data.length > 8 * 1024 * 1024) return obj;

    NSData *needle = [@"Essentials" dataUsingEncoding:NSUTF8StringEncoding];
    if ([data rangeOfData:needle options:0 range:NSMakeRange(0, data.length)].location == NSNotFound) return obj;

    NSInteger removed = 0;
    NSMutableString *ev = [NSMutableString string];
    id out = THSXStripWalk(obj, &removed, ev, @"root");
    if (removed > 0) {
        gJSONStripCount += removed;
        if (!gJSONStripNote) {
            gJSONStripNote = [NSString stringWithFormat:@"JSON 剔除 %ld 个 Essentials 节点（%lu 字节）\n%@",
                              (long)removed, (unsigned long)data.length, ev];
            THSXHQWriteStripNote(gJSONStripNote);
        }
        THSXLog(@"HQ JSON 剔除 Essentials 节点 %ld 个", (long)removed);
        return out;
    }
    return obj;
}

static void THSXHQInstallJSONHook(void) {
    if (gJSONHooked) return;
    Method m = class_getClassMethod([NSJSONSerialization class], @selector(JSONObjectWithData:options:error:));
    if (!m) return;
    gJSONHooked = YES;
    gOrigJSONParse = (id (*)(id, SEL, NSData *, NSUInteger, NSError **))method_getImplementation(m);
    method_setImplementation(m, (IMP)HK_JSONParse);
    THSXHQNote(@"已挂 +[NSJSONSerialization JSONObjectWithData:options:error:]（从 DSL JSON 剔除点评卡）");
}

#pragma mark - 头部塌陷：把点评卡留下的 113pt 空白从原生 header 里切掉
//
// 现场证据（hq-scan-20261209-150645）：
//   H5 页面顶部有一个占位块 div#iosHead，高度 1092 css px = 364pt，正好等于原生 header cell 的高度；
//   原生那串卡只画到 243pt（72+101+70），剩下的 121pt 是空的 —— 画面上的「空白」就是它。
//   JSON 层剔除只能删卡片，删不掉这个 364 的高度（App 自己的 header 高度/meta 还在用它）。
// 做法：把宿主 cell 及其同级包装 UIView 的高度切到「最后一张卡的下边缘」，同时把 #iosHead 改成同样的 pt，
// 两边一起收，才不会出现「原生收了 H5 还留着」或反之。
// 注意：只在定时巡检里改 frame（不在任何 layout 回调里改），避免 1.10.0 那种递归。

static __weak UIView *gEssLive = nil;
static CGFloat gHeaderCutH = 0;
static NSInteger gCollapseRuns = 0;
static CGFloat gHeaderOrigH = 0;

static UIView *THSXHQFindEssentialsLive(UIView *root) {
    if (!root) return nil;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    NSInteger guard = 0;
    while (stack.count && guard < 30000) {
        guard++;
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([NSStringFromClass([v class]) hasSuffix:@"MarketEssentialsDSL"]) return v;
        [stack addObjectsFromArray:v.subviews];
    }
    return nil;
}

/// 返回塌陷后的 header 高度；<=0 表示这次没处理（不在行情页 / 没有点评卡 / 值不合理）
CGFloat THSXHQCollapseHeader(void) {
    if (![THSXHQ shouldClean:@"review"]) return 0;
    UIView *key = THSXKeyWindow();
    if (!key) return 0;

    UIView *ess = gEssLive;
    if (!ess || !ess.window) {
        ess = THSXHQFindEssentialsLive(key);
        gEssLive = ess;
    }
    if (!ess) return 0;

    UIView *flex = ess.superview;
    if (!flex || [NSStringFromClass([flex class]) rangeOfString:@"Flex"].location == NSNotFound) return 0;

    UIView *cell = nil, *cur = flex;
    NSInteger up = 0;
    while (cur && up < 12) {
        if ([cur isKindOfClass:[UITableViewCell class]] || [cur isKindOfClass:[UICollectionViewCell class]]) {
            cell = cur;
            break;
        }
        cur = cur.superview;
        up++;
    }
    if (!cell) return 0;

    // 最后一张卡的下边缘（点评卡所在 Flex 的顶边）= 该保留的高度
    CGRect r = [cell convertRect:flex.bounds fromView:flex];
    CGFloat target = CGRectGetMinY(r);
    if (target < 80 || target > 600) return 0;
    if (gHeaderOrigH <= 0) gHeaderOrigH = cell.frame.size.height;

    gCollapseRuns++;
    if (!flex.hidden) flex.hidden = YES;

    if (fabs(cell.frame.size.height - target) > 1.0) {
        cell.clipsToBounds = YES;
        if ([cell isKindOfClass:[UITableViewCell class]]) {
            ((UITableViewCell *)cell).contentView.clipsToBounds = YES;
        } else if ([cell isKindOfClass:[UICollectionViewCell class]]) {
            ((UICollectionViewCell *)cell).contentView.clipsToBounds = YES;
        }
        CGRect f = cell.frame;
        f.size.height = target;
        cell.frame = f;
    }
    // 同高度的外层包装 UIView 一起收（否则那层仍然 364，挡住下面 H5 的点击）
    UIView *p = cell.superview;
    NSInteger pn = 0;
    while (p && pn < 3) {
        if ([p isKindOfClass:[UIScrollView class]] || [p isKindOfClass:[UITableView class]]) break;
        CGFloat ph = p.frame.size.height;
        if (fabs(ph - gHeaderOrigH) > 1.0) break;
        if (ph > target + 1.0) {
            CGRect pf = p.frame;
            pf.size.height = target;
            p.frame = pf;
        }
        p = p.superview;
        pn++;
    }
    gHeaderCutH = target;
    return target;
}

#pragma mark - 安装 / 巡检

+ (void)installHooks {
    if (!gInstallNotes) gInstallNotes = [NSMutableArray array];

    if (!gReviewHooked) {
        Class review = NSClassFromString(@"HXHQMarketReviewCard");
        if (review) {
            gReviewHooked = YES;
            THSXHQNote(@"HXHQMarketReviewCard 存在（旧版 DSL 卡，本版可能未使用）");
            THSXHQSwap(review, @"getCardHeight", (IMP)HK_ReviewHeight, (IMP *)&gOrigReviewHeight);
            THSXHQSwap(review, @"sizeThatFits:", (IMP)HK_ReviewSizeThatFits, (IMP *)&gOrigReviewSizeThatFits);
            THSXHQSwap(review, @"needShowCommnetView", (IMP)HK_ReviewNeedComment, (IMP *)&gOrigReviewNeedComment);
            THSXHQSwap(review, @"needShowReviewView", (IMP)HK_ReviewNeedReview, (IMP *)&gOrigReviewNeedReview);
            THSXHQSwap(review, @"setupUI", (IMP)HK_ReviewSetupUI, (IMP *)&gOrigReviewSetupUI);
            THSXHQSwap(review, @"updateViews", (IMP)HK_ReviewUpdateViews, (IMP *)&gOrigReviewUpdateViews);
            THSXHQSwap(review, @"onDSLPageAppeared", (IMP)HK_ReviewPageAppeared, (IMP *)&gOrigReviewPageAppeared);
            THSXHQSwap(review, @"requestComment", (IMP)HK_ReviewRequestComment, (IMP *)&gOrigReviewRequestComment);
        }
    }

    if (!gFuncModuleHooked) {
        Class funcModule = NSClassFromString(@"HXHQHUFunctionsModule");
        if (funcModule) {
            gFuncModuleHooked = YES;
            THSXHQSwap(funcModule, @"contentHeight", (IMP)HK_FuncModuleHeight, (IMP *)&gOrigFuncModuleHeight);
            THSXHQSwap(funcModule, @"cellForModule", (IMP)HK_FuncModuleCell, (IMP *)&gOrigFuncModuleCell);
            THSXHQSwap(funcModule, @"startRequest", (IMP)HK_FuncModuleStartRequest, (IMP *)&gOrigFuncModuleStartRequest);
        }
    }

    if (!gFuncViewHooked) {
        Class funcView = NSClassFromString(@"HXHQHUFunctionsView");
        if (funcView) {
            gFuncViewHooked = YES;
            THSXHQSwap(funcView, @"contentHeight", (IMP)HK_FuncViewHeight, (IMP *)&gOrigFuncViewHeight);
            THSXHQSwap(funcView, @"layoutSubviews", (IMP)HK_FuncViewLayout, (IMP *)&gOrigFuncViewLayout);
        }
    }

    // Swift 类可能随动态库延迟加载，所以这里每次巡检都补一次（成功后打标）
    if (!gEssentialsHooked) {
        Class essentials = THSXClassBySuffix(@"MarketEssentialsDSL");
        if (essentials) {
            gEssentialsHooked = YES;
            THSXHQSwap(essentials, @"sizeThatFits:", (IMP)HK_EssentialsSize, (IMP *)&gOrigEssentialsSize);
            if (!gEssentialsLayoutHooked) {
                gEssentialsLayoutHooked = YES;
                if (!THSXHQAddOverride(essentials, @"layoutSubviews",
                                       (IMP)HK_EssentialsLayout, (IMP *)&gOrigEssentialsLayout)) {
                    THSXHQNote(@"点评卡 -layoutSubviews 无法安全覆写，已放弃（只靠 JSON 数据层）");
                }
            }
            THSXHQNote([NSString stringWithFormat:@"已挂 %@ -sizeThatFits: / -layoutSubviews",
                        NSStringFromClass(essentials)]);
        }
    }

    THSXHQInstallJSONHook();
}

/// 兜底巡检：hook 没覆盖到的实例（例如 hook 装好之前就已创建），按类名藏掉
+ (void)sweepView:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 16 || view.hidden) return;

    NSString *cls = NSStringFromClass([view class]);
    if ([cls hasSuffix:@"HXHQMarketReviewCard"] && [self shouldClean:@"review"]) {
        view.hidden = YES;
        return;
    }
    if (([cls hasSuffix:@"HXHQHUFunctionsView"] || [cls hasSuffix:@"HXHQHUFunctionsCell"]) &&
        [self shouldClean:@"functions"]) {
        view.hidden = YES;
        return;
    }
    for (UIView *sub in view.subviews) {
        [self sweepView:sub depth:depth + 1];
    }
}

+ (void)sweep {
    if (THSXDisabled()) return;
    if (!gEssentialsHooked) [self installHooks];
    if (![self anyCleanEnabled]) return;
    UIWindow *key = THSXKeyWindow();
    if (!key) return;
    [self sweepView:key depth:0];
}

+ (void)startWatching {
    if (THSXDisabled()) {
        THSXLog(@"检测到 Documents/THSX/disable，全部 hook 不装");
        return;
    }
    [self installHooks];
    if (gHQTimer) return;

    gHQTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!gHQTimer) return;
    dispatch_source_set_timer(gHQTimer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                              (uint64_t)(1.5 * NSEC_PER_SEC),
                              (uint64_t)(0.2 * NSEC_PER_SEC));
    dispatch_source_set_event_handler(gHQTimer, ^{
        @autoreleasepool {
            [self sweep];
        }
    });
    dispatch_resume(gHQTimer);
    THSXLog(@"HQ 巡检启动（清理块：%@）", [[self cleanTokens] componentsJoinedByString:@","]);
}

@end

#pragma mark - 诊断：行情页结构扫描 v2

#if THSX_DIAG

static NSString *THSXHQFrameStr(CGRect r) {
    return [NSString stringWithFormat:@"{%.0f,%.0f %.0fx%.0f}", r.origin.x, r.origin.y, r.size.width, r.size.height];
}

static NSString *THSXHQCleanText(NSString *s, NSUInteger max) {
    if (![s isKindOfClass:[NSString class]] || s.length == 0) return @"";
    NSString *t = [s stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    t = [t stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (t.length > max) t = [[t substringToIndex:max] stringByAppendingString:@"…"];
    return t;
}

static NSString *THSXHQChainOf(UIView *view, NSInteger maxUp) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    UIView *cur = view.superview;
    NSInteger n = 0;
    while (cur && n < maxUp) {
        [names addObject:[NSString stringWithFormat:@"%@ %@", THSXNameOf(cur), THSXHQFrameStr(cur.frame)]];
        cur = cur.superview;
        n++;
    }
    return [names componentsJoinedByString:@" ⊂ "];
}

static NSArray<NSString *> *THSXHQAllClasses(void) {
    static NSArray<NSString *> *cache = nil;
    if (cache) return cache;
    int count = objc_getClassList(NULL, 0);
    if (count <= 0) return @[];
    Class *classes = (__unsafe_unretained Class *)malloc(sizeof(Class) * (size_t)count);
    if (!classes) return @[];
    count = objc_getClassList(classes, count);
    NSMutableArray<NSString *> *arr = [NSMutableArray arrayWithCapacity:(NSUInteger)count];
    for (int i = 0; i < count; i++) {
        const char *n = class_getName(classes[i]);
        if (!n) continue;
        NSString *str = [NSString stringWithUTF8String:n];
        if (str.length) [arr addObject:str];
    }
    free(classes);
    cache = [arr copy];
    return cache;
}

static void THSXHQGrabTexts(UIView *view, NSInteger depth, NSMutableArray<NSString *> *out) {
    if (!view || depth > 4 || out.count >= 5) return;
    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = THSXHQCleanText(((UILabel *)view).text, 20);
        if (t.length) [out addObject:t];
    } else if ([view isKindOfClass:[UIButton class]]) {
        NSString *t = THSXHQCleanText([(UIButton *)view currentTitle], 20);
        if (t.length) [out addObject:t];
    }
    for (UIView *sub in view.subviews) {
        THSXHQGrabTexts(sub, depth + 1, out);
        if (out.count >= 5) return;
    }
}

/// 可见文字 + 祖先链：用来把屏幕上看到的「收盘点评 / 选股 / 打新日历」直接对回类名
static void THSXHQAppendAnchors(NSMutableString *sb, UIView *view, NSInteger depth,
                                NSMutableDictionary<NSString *, NSNumber *> *seen, NSInteger *budget) {
    if (!view || depth > 26 || *budget <= 0) return;
    if (!view.hidden && view.alpha > 0.05 && view.frame.size.width >= 6 && view.frame.size.height >= 6) {
        NSString *raw = nil;
        if ([view isKindOfClass:[UILabel class]]) raw = ((UILabel *)view).text;
        else if ([view isKindOfClass:[UIButton class]]) raw = [(UIButton *)view currentTitle];
        NSString *t = THSXHQCleanText(raw, 24);
        if (t.length >= 2 && !seen[t]) {
            seen[t] = @1;
            (*budget)--;
            [sb appendFormat:@"「%@」 %@ %@\n    ⊂ %@\n",
             t, THSXNameOf(view), THSXHQFrameStr(view.frame), THSXHQChainOf(view, 8)];
        }
    }
    for (UIView *sub in view.subviews) {
        THSXHQAppendAnchors(sb, sub, depth + 1, seen, budget);
        if (*budget <= 0) return;
    }
}

static void THSXHQAppendScrolls(NSMutableString *sb, UIView *view, NSInteger depth, NSInteger *count) {
    if (!view || depth > 26) return;
    NSString *cls = NSStringFromClass([view class]);

    if ([view isKindOfClass:[UIScrollView class]]) {
        (*count)++;
        UIScrollView *sv = (UIScrollView *)view;
        NSString *extra = @"";
        if ([sv isKindOfClass:[UITableView class]]) {
            UITableView *tv = (UITableView *)sv;
            NSMutableArray *rows = [NSMutableArray array];
            NSInteger ns = [tv numberOfSections];
            for (NSInteger i = 0; i < MIN(ns, 10); i++) [rows addObject:@([tv numberOfRowsInSection:i])];
            extra = [NSString stringWithFormat:@" 表 sections=%ld rows=%@ ds=%@",
                     (long)ns, [rows componentsJoinedByString:@","], THSXNameOf(tv.dataSource)];
        } else if ([sv isKindOfClass:[UICollectionView class]]) {
            UICollectionView *cv = (UICollectionView *)sv;
            NSMutableArray *items = [NSMutableArray array];
            NSInteger ns = [cv numberOfSections];
            for (NSInteger i = 0; i < MIN(ns, 10); i++) [items addObject:@([cv numberOfItemsInSection:i])];
            extra = [NSString stringWithFormat:@" 集合 sections=%ld items=%@ ds=%@ layout=%@",
                     (long)ns, [items componentsJoinedByString:@","],
                     THSXNameOf(cv.dataSource), THSXNameOf(cv.collectionViewLayout)];
        }
        [sb appendFormat:@"[滚动] %@ %@ content=%.0fx%.0f%@\n", THSXNameOf(view),
         THSXHQFrameStr(sv.frame), sv.contentSize.width, sv.contentSize.height, extra];

        NSArray *cells = nil;
        if ([sv isKindOfClass:[UITableView class]]) cells = ((UITableView *)sv).visibleCells;
        else if ([sv isKindOfClass:[UICollectionView class]]) cells = ((UICollectionView *)sv).visibleCells;
        NSInteger shown = 0;
        for (UIView *cell in cells) {
            if (shown >= 24) break;
            shown++;
            NSMutableArray<NSString *> *texts = [NSMutableArray array];
            THSXHQGrabTexts(cell, 0, texts);
            [sb appendFormat:@"   cell %@ x=%.0f y=%.0f w=%.0f h=%.0f %@\n", THSXNameOf(cell),
             cell.frame.origin.x, cell.frame.origin.y, cell.frame.size.width, cell.frame.size.height,
             texts.count ? [NSString stringWithFormat:@"文本=%@", [texts componentsJoinedByString:@"|"]] : @""];
            if (cells.count <= 6) {
                UIView *box = cell;
                if ([cell isKindOfClass:[UITableViewCell class]]) box = ((UITableViewCell *)cell).contentView;
                else if ([cell isKindOfClass:[UICollectionViewCell class]]) box = ((UICollectionViewCell *)cell).contentView;
                NSMutableArray<NSString *> *subs = [NSMutableArray array];
                for (UIView *sub in box.subviews) {
                    if (subs.count >= 8) break;
                    [subs addObject:[NSString stringWithFormat:@"%@ %@", THSXNameOf(sub), THSXHQFrameStr(sub.frame)]];
                }
                [sb appendFormat:@"       内含 %@\n", [subs componentsJoinedByString:@", "]];
            }
        }
    } else if ([cls containsString:@"WebView"] || [cls containsString:@"Webview"] || [cls containsString:@"Hummer"]) {
        NSString *url = @"";
        @try {
            id u = [view valueForKey:@"URL"];
            if (u) url = THSXHQCleanText([u description], 90);
        } @catch (NSException *e) {}
        [sb appendFormat:@"[H5] %@ %@ url=%@ 子视图=%lu\n", cls,
         THSXHQFrameStr(view.frame), url, (unsigned long)view.subviews.count];
    }

    for (UIView *sub in view.subviews) {
        THSXHQAppendScrolls(sb, sub, depth + 1, count);
    }
}

static void THSXHQAppendTree(NSMutableString *sb, UIView *view, NSInteger depth, NSInteger *budget) {
    if (!view || *budget <= 0 || depth > 22) return;
    (*budget)--;
    NSMutableString *pad = [NSMutableString string];
    for (NSInteger i = 0; i < depth && i < 14; i++) [pad appendString:@"  "];
    [sb appendFormat:@"%@%@ %@%@\n", pad, THSXNameOf(view), THSXHQFrameStr(view.frame),
     view.hidden ? @" hidden" : @""];
    for (UIView *sub in view.subviews) {
        THSXHQAppendTree(sb, sub, depth + 1, budget);
        if (*budget <= 0) return;
    }
}

static void THSXHQCountClasses(UIView *view, NSInteger depth, NSMutableDictionary<NSString *, NSNumber *> *counts) {
    if (!view || depth > 30) return;
    NSString *n = THSXNameOf(view);
    counts[n] = @([counts[n] integerValue] + 1);
    for (UIView *sub in view.subviews) {
        THSXHQCountClasses(sub, depth + 1, counts);
    }
}

@implementation THSXHQ (Diag)

+ (NSString *)scanReport {
    NSMutableString *sb = [NSMutableString string];
    [sb appendString:@"=== 行情页扫描 v2（THSX diag）===\n"];

    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    [sb appendFormat:@"时间: %@\n", [fmt stringFromDate:[NSDate date]]];

    NSDictionary *info = [[NSBundle mainBundle] infoDictionary];
    [sb appendFormat:@"App: %@ %@ (build %@)\n",
     info[@"CFBundleName"] ?: @"?",
     info[@"CFBundleShortVersionString"] ?: @"?",
     info[@"CFBundleVersion"] ?: @"?"];
    [sb appendFormat:@"壳: %@  清理块: %@\n",
     NSClassFromString(@"THSXPanel") ? @"diag" : @"clean",
     [[THSXHQ cleanTokens] componentsJoinedByString:@","]];

    NSArray<UIWindow *> *wins = THSXAppWindows();
    [sb appendFormat:@"窗口: %lu 个\n", (unsigned long)wins.count];
    for (UIWindow *w in wins) {
        [sb appendFormat:@"  %@ level=%.0f hidden=%d key=%d root=%@\n",
         THSXHQFrameStr(w.bounds), w.windowLevel, w.hidden ? 1 : 0, w.isKeyWindow ? 1 : 0,
         THSXNameOf(w.rootViewController)];
    }

    [sb appendString:@"\n---------- 0. hook 安装记录 ----------\n"];
    if (gInstallNotes.count == 0) [sb appendString:@"（空）\n"];
    for (NSString *line in gInstallNotes) [sb appendFormat:@"%@\n", line];

    UIWindow *key = THSXKeyWindow();
    if (!key) {
        [sb appendString:@"\n拿不到 keyWindow\n"];
        return sb;
    }

    // ---------- 1. VC 链 ----------
    [sb appendString:@"\n---------- 1. VC 链 ----------\n"];
    NSMutableString *pad = [NSMutableString string];
    UIViewController *vc = key.rootViewController;
    UIView *root = key;
    NSInteger level = 0;
    while (vc && level < 12) {
        UIView *v = vc.isViewLoaded ? vc.view : nil;
        [sb appendFormat:@"%@%@ view=%@ %@ 子视图=%lu title=「%@」\n",
         pad, THSXNameOf(vc), THSXNameOf(v), v ? THSXHQFrameStr(v.frame) : @"-",
         (unsigned long)v.subviews.count, vc.title ?: @""];
        if (v && [NSStringFromClass([vc class]) containsString:@"HXHQ"]) root = v;
        [pad appendString:@"  "];

        UIViewController *next = vc.presentedViewController;
        if (!next) {
            if ([vc isKindOfClass:[UITabBarController class]]) {
                next = ((UITabBarController *)vc).selectedViewController;
            } else if ([vc isKindOfClass:[UINavigationController class]]) {
                next = ((UINavigationController *)vc).topViewController;
            } else {
                next = vc.childViewControllers.firstObject;
            }
        }
        vc = next;
        level++;
    }
    [sb appendFormat:@"\n扫描根: %@ %@\n", THSXNameOf(root), THSXHQFrameStr(root.frame)];

    // ---------- 2. 运行时类名关键字命中 ----------
    [sb appendString:@"\n---------- 2. 运行时类名（关键字命中，每条最多 22 个）----------\n"];
    NSArray<NSString *> *all = THSXHQAllClasses();
    [sb appendFormat:@"运行时类总数: %lu\n", (unsigned long)all.count];
    NSArray<NSString *> *keywords = @[@"Review", @"Comment", @"DaPan", @"HUFunctions",
                                      @"HUModule", @"HQModule", @"Module", @"DSL"];
    for (NSString *kw in keywords) {
        NSMutableArray<NSString *> *hits = [NSMutableArray array];
        for (NSString *name in all) {
            if (hits.count >= 22) break;
            if (![name containsString:kw]) continue;
            BOOL relevant = [name containsString:@"HQ"] || [name containsString:@"HU"] ||
                            [name containsString:@"Market"] || [name containsString:@"DSL"];
            if (!relevant) continue;
            [hits addObject:THSXDisplayName(name)];
        }
        [sb appendFormat:@"[%@] %lu: %@\n", kw, (unsigned long)hits.count,
         hits.count ? [hits componentsJoinedByString:@", "] : @"无"];
    }

    // ---------- 3. 文本锚点 ----------
    [sb appendString:@"\n---------- 3. 可见文字锚点（文字 → 类名 → 祖先链）----------\n"];
    NSMutableDictionary<NSString *, NSNumber *> *seenTexts = [NSMutableDictionary dictionary];
    NSInteger anchorBudget = 110;
    THSXHQAppendAnchors(sb, root, 0, seenTexts, &anchorBudget);
    if (anchorBudget <= 0) [sb appendString:@"（已达上限，只截了前 110 条）\n"];

    // ---------- 4. 滚动容器 ----------
    [sb appendString:@"\n---------- 4. 滚动容器 / 表格 / 集合 / H5 ----------\n"];
    NSInteger scrollCount = 0;
    THSXHQAppendScrolls(sb, root, 0, &scrollCount);
    if (scrollCount == 0) [sb appendString:@"（扫描根下面没有 UIScrollView/UIScrollView 子类）\n"];

    // ---------- 5. 视图树 ----------
    [sb appendString:@"\n---------- 5. 视图树（最多 420 行）----------\n"];
    NSInteger treeBudget = 420;
    THSXHQAppendTree(sb, root, 0, &treeBudget);
    if (treeBudget <= 0) [sb appendString:@"（已截断）\n"];

    // ---------- 6. 类名直方图 ----------
    [sb appendString:@"\n---------- 6. 视图类名直方图（Top 100）----------\n"];
    NSMutableDictionary<NSString *, NSNumber *> *counts = [NSMutableDictionary dictionary];
    THSXHQCountClasses(root, 0, counts);
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *name in counts) {
        [lines addObject:[NSString stringWithFormat:@"%06ld %@", (long)[counts[name] integerValue], name]];
    }
    [lines sortUsingSelector:@selector(compare:)];
    NSInteger shown = 0;
    for (NSInteger i = (NSInteger)lines.count - 1; i >= 0 && shown < 100; i--, shown++) {
        [sb appendFormat:@"  %@\n", lines[(NSUInteger)i]];
    }

    // ---------- 7. 原生「收盘点评」卡 ----------
    [sb appendString:@"\n---------- 7. 原生卡（MarketEssentialsDSL）----------\n"];
    [sb appendString:[THSXWeb nativeDump]];
    [sb appendString:@"\n--- 7b. 数据层 / 布局层钩子状态 ---\n"];
    [sb appendString:[self essentialsDump]];

    // ---------- 8. H5 DOM ----------
    [sb appendString:@"\n---------- 8. H5 DOM（JSON）----------\n"];
    [sb appendString:[THSXWeb lastDOMDump]];
    [sb appendString:@"\n"];

    return sb;
}

#pragma mark - 点评卡数据层转储

static void THSXCollectEssentials(UIView *v, NSInteger depth, NSMutableArray<UIView *> *out) {
    if (!v || depth > 34 || out.count > 6) return;
    if ([NSStringFromClass([v class]) hasSuffix:@"MarketEssentialsDSL"]) {
        [out addObject:v];
        return;
    }
    for (UIView *sub in v.subviews) THSXCollectEssentials(sub, depth + 1, out);
}

static NSString *THSXClassMethods(id obj, NSArray<NSString *> *keywords, NSInteger max) {
    if (!obj) return @"（nil）";
    NSMutableArray<NSString *> *hits = [NSMutableArray array];
    unsigned int n = 0;
    Method *ms = class_copyMethodList(object_getClass(obj), &n);
    // object_getClass(obj) 是元类，拿的是类方法；实例方法要 [obj class]
    free(ms);
    ms = class_copyMethodList([obj class], &n);
    if (!ms) return @"（无）";
    for (unsigned int i = 0; i < n && (NSInteger)hits.count < max; i++) {
        NSString *name = NSStringFromSelector(method_getName(ms[i]));
        for (NSString *kw in keywords) {
            if ([name rangeOfString:kw options:NSCaseInsensitiveSearch].location != NSNotFound) {
                [hits addObject:name];
                break;
            }
        }
    }
    free(ms);
    return hits.count ? [hits componentsJoinedByString:@", "] : @"（无）";
}

/// 只读数值/对象 ivar，遇到结构体跳过（避免读到野指针）
static NSString *THSXIvarValues(id obj) {
    if (!obj) return @"（nil）";
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    unsigned int n = 0;
    Ivar *ivars = class_copyIvarList([obj class], &n);
    if (!ivars) return @"（无）";
    for (unsigned int i = 0; i < n && i < 40; i++) {
        const char *name = ivar_getName(ivars[i]);
        const char *type = ivar_getTypeEncoding(ivars[i]);
        if (!name || !type) continue;
        NSString *val = nil;
        if (type[0] == '@') {
            id o = object_getIvar(obj, ivars[i]);
            if (!o) val = @"nil";
            else {
                NSString *d = [o isKindOfClass:[NSString class]] || [o isKindOfClass:[NSNumber class]]
                              ? [o description] : [NSString stringWithFormat:@"<%@ %p>", THSXNameOf(o), o];
                val = d.length > 70 ? [[d substringToIndex:70] stringByAppendingString:@"…"] : d;
            }
        } else if (type[0] == 'd') {
            val = [NSString stringWithFormat:@"%.2f", *(double *)((char *)(__bridge void *)obj + ivar_getOffset(ivars[i]))];
        } else if (type[0] == 'q' || type[0] == 'Q') {
            val = [NSString stringWithFormat:@"%lld", *(long long *)((char *)(__bridge void *)obj + ivar_getOffset(ivars[i]))];
        } else if (type[0] == 'i' || type[0] == 'I') {
            val = [NSString stringWithFormat:@"%d", *(int *)((char *)(__bridge void *)obj + ivar_getOffset(ivars[i]))];
        } else if (type[0] == 'B') {
            val = *(BOOL *)((char *)(__bridge void *)obj + ivar_getOffset(ivars[i])) ? @"YES" : @"NO";
        } else {
            continue;   // 结构体/指针等直接跳过
        }
        [lines addObject:[NSString stringWithFormat:@"%@(%s)=%@", [NSString stringWithUTF8String:name], type, val]];
    }
    free(ivars);
    return lines.count ? [lines componentsJoinedByString:@"; "] : @"（无非结构体 ivar）";
}

static NSString *THSXTryKVC(id obj, NSArray<NSString *> *keys) {
    for (NSString *k in keys) {
        @try {
            id v = [obj valueForKey:k];
            if (v) {
                NSString *d = [v isKindOfClass:[NSString class]] ? v : [v description];
                if (d.length > 700) d = [[d substringToIndex:700] stringByAppendingString:@"…"];
                return [NSString stringWithFormat:@"%@ = %@", k, d];
            }
        } @catch (NSException *e) { }
    }
    return @"（取不到）";
}

+ (NSString *)essentialsDump {
    NSMutableString *sb = [NSMutableString string];

    [sb appendFormat:@"JSON 钩子: %@   剔除累计 %ld 个节点\n",
     gJSONHooked ? @"已装" : @"未装", (long)gJSONStripCount];
    if (gJSONStripNote.length) {
        [sb appendFormat:@"%@\n", gJSONStripNote];
    } else {
        [sb appendString:@"（还没拦到含 Essentials 的 JSON —— 若页面刷新过仍为空，说明这份 DSL 数据不是 NSJSONSerialization 解析的）\n"];
    }
    [sb appendFormat:@"-sizeThatFits: 被调用 %ld 次   -layoutSubviews 被调用 %ld 次   自身高度压 0: %@\n",
     (long)gEssentialsSizeCalls, (long)gEssentialsLayoutCalls, gEssentialsZeroLogged ? @"已生效" : @"未触发"];

    for (NSString *sel in @[@"dsl_sizeThatFits:", @"dsl_sizeThatFitsMinimumSize:maximumSize:",
                            @"dsl_applyLayoutPreservingOrigin:affectedShadowViews:"]) {
        Method m = class_getInstanceMethod([UIView class], NSSelectorFromString(sel));
        const char *t = m ? method_getTypeEncoding(m) : NULL;
        [sb appendFormat:@"UIView -%@  编码=%s\n", sel, t ? t : "（不存在）"];
    }

    UIWindow *key = THSXKeyWindow();
    NSMutableArray<UIView *> *found = [NSMutableArray array];
    for (UIWindow *w in THSXAppWindows()) THSXCollectEssentials(w, 0, found);
    (void)key;

    [sb appendFormat:@"活着的点评卡实例: %lu 个\n", (unsigned long)found.count];
    NSInteger idx = 0;
    for (UIView *v in found) {
        idx++;
        [sb appendFormat:@"[%ld] %@ %@  hidden=%d\n", (long)idx, THSXNameOf(v), THSXHQFrameStr(v.frame), v.hidden ? 1 : 0];
        UIView *sup = v.superview;
        NSInteger up = 0;
        while (sup && up < 6) {
            [sb appendFormat:@"   ↑ %@ %@\n", THSXNameOf(sup), THSXHQFrameStr(sup.frame)];
            sup = sup.superview;
            up++;
        }
        id node = nil;
        for (NSString *k in @[@"dsl_node", @"dslNode", @"node", @"dsl_renderObject"]) {
            @try { node = [v valueForKey:k]; } @catch (NSException *e) { }
            if (node) break;
        }
        [sb appendFormat:@"   node: %@\n", node ? THSXNameOf(node) : @"（取不到）"];
        if (node) {
            [sb appendFormat:@"     ivars: %@\n", THSXIvarValues(node)];
            [sb appendFormat:@"     含 size/height/layout/style 的方法: %@\n",
             THSXClassMethods(node, @[@"size", @"height", @"layout", @"style", @"frame", @"node"], 40)];
            id style = nil;
            for (NSString *k in @[@"style", @"nodeStyle", @"dsl_style"]) {
                @try { style = [node valueForKey:k]; } @catch (NSException *e) { }
                if (style) break;
            }
            [sb appendFormat:@"     style: %@\n", style ? THSXNameOf(style) : @"（取不到）"];
            if (style) {
                [sb appendFormat:@"       ivars: %@\n", THSXIvarValues(style)];
                [sb appendFormat:@"       desc: %@\n", THSXTryKVC(style, @[@"description"])];
            }
            [sb appendFormat:@"     原始节点: %@\n", THSXTryKVC(node, @[@"originDict", @"originDictionary", @"jsonDict", @"data", @"props", @"attributes"])];
        }
        // 父 Flex 的类名（下一版若要直接 hook Flex 的高度赋值，用这个类）
        Class flexCls = [v.superview class];
        [sb appendFormat:@"   父容器类: %@（-setFrame: 存在? %@）\n",
         flexCls ? NSStringFromClass(flexCls) : @"nil",
         flexCls && class_getInstanceMethod(flexCls, @selector(setFrame:)) ? @"是" : @"否"];
    }

    [sb appendString:@"\n--- 7c. 头部塌陷（点评卡留白） ---\n"];
    [sb appendFormat:@"review 清理: %@   塌陷执行 %ld 次   原始 header: %.0f   目标: %.0f\n",
     [self shouldClean:@"review"] ? @"开" : @"关", (long)gCollapseRuns,
     gHeaderOrigH, gHeaderCutH];
    UIView *live = gEssLive;
    if (live && live.superview) {
        CGFloat flexY = live.superview.frame.origin.y;
        UIView *pc = live.superview;
        NSInteger u = 0;
        while (pc && u < 12) {
            if ([pc isKindOfClass:[UITableViewCell class]] || [pc isKindOfClass:[UICollectionViewCell class]]) break;
            pc = pc.superview;
            u++;
        }
        [sb appendFormat:@"Flex.y=%.0f   当前 header cell 高=%.0f   %@\n",
         flexY, pc ? pc.frame.size.height : -1,
         (pc && fabs(pc.frame.size.height - flexY) < 1.5) ? @"已对齐" : @"未对齐"];
        if (pc && pc.superview) {
            [sb appendFormat:@"   cell 外层: %@ %.0f 高\n",
             THSXNameOf(pc.superview), pc.superview.frame.size.height];
        }
    } else {
        [sb appendString:@"（没找到活的点评卡，塌陷未介入）\n"];
    }
    [sb appendString:@"H5 侧: div#iosHead 由 tick 每 2s 校正为「目标 × (innerWidth/vwPt)」px\n"];

    return sb;
}

@end

#endif
