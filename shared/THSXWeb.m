//
//  THSXWeb.m
//  行情页 H5 清理 + DOM 探测
//
//  背景（1.8.0 扫描实测）：
//    行情页 = HXCWKWebView 加载 https://localhost:8088/hxapp/hqMarket/index.html
//    顶部 0–356pt 是原生 DSL 卡片叠在 WKScrollView 上（MarketEssentialsDSL 等），
//    「选股/打新日历/ETF基金/热榜/大盘回顾/北交所」宫格则是页面里的 DOM，原生侧零节点。
//
//  做法：
//    - 不 import WebKit、不链 WebKit：运行时从已加载的 WKWebView 上取
//      evaluateJavaScript:completionHandler: 的 IMP 直接调，避免额外的框架依赖。
//    - 注入的 JS 幂等（window.__thsxH5 标记），每 2s 补一次；页面重载后自动重装。
//    - 找宫格的方式是「文字锚点 + 最低公共祖先」：命中 ≥3 个已知栏目文字才动手，
//      再往上最多爬 4 层（限宽 ≤1.15 倍、限高 <500），因此不会误伤整页。
//    - 删除用 display:none !important + 1.5s 重试，前端重渲染后仍然生效。
//
//  安全边界：只改 DOM 样式，不删节点、不劫持请求、不改 App 数据结构。
//

#import "THSXWeb.h"
#import "THSXCore.h"
#import <objc/runtime.h>

static dispatch_source_t gWebTimer = nil;
static NSString *gLastDOM = nil;
static NSInteger gTick = 0;

#pragma mark - 配置

static NSString *THSXWebConfigPath(void) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    NSString *dir = [doc stringByAppendingPathComponent:@"THSX"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:NULL];
    return [dir stringByAppendingPathComponent:@"h5-clean.txt"];
}

static NSArray<NSString *> *gWebTokens = nil;
static NSTimeInterval gWebTokensAt = 0;

@implementation THSXWeb

+ (NSArray<NSString *> *)cleanTokens {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (gWebTokens && now - gWebTokensAt < 2.0) return gWebTokens;

    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *content = [NSString stringWithContentsOfFile:THSXWebConfigPath()
                                                  encoding:NSUTF8StringEncoding
                                                     error:NULL];
    if (content == nil) {
        [out addObject:@"grid"];        // 没配过 -> 默认清理宫格
    } else {
        for (NSString *line in [content componentsSeparatedByString:@"\n"]) {
            NSString *t = [[line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
            if (!t.length || [t hasPrefix:@"#"]) continue;
            if ([t isEqualToString:@"off"] || [t isEqualToString:@"none"] || [t isEqualToString:@"0"]) continue;
            if (![out containsObject:t]) [out addObject:t];
        }
    }
    gWebTokens = [out copy];
    gWebTokensAt = now;
    return gWebTokens;
}

+ (BOOL)shouldClean:(NSString *)block {
    if (!block.length) return NO;
    return [[self cleanTokens] containsObject:block.lowercaseString];
}

+ (void)setCleanEnabled:(BOOL)on {
    NSString *text = on ? @"# 行情页 H5 要清理的块：grid=功能宫格（选股/打新日历/ETF基金…）\ngrid\n"
                        : @"# 空 = H5 只探测不删\n";
    [text writeToFile:THSXWebConfigPath() atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    gWebTokens = nil;
    gWebTokensAt = 0;
    THSXLog(@"WEB 开关 -> %@", on ? @"开" : @"关");
}

#pragma mark - 喂 JS 给 WKWebView（不依赖 WebKit 头文件）

typedef void (*THSXJSEvalIMP)(id, SEL, NSString *, void (^)(id, NSError *));

static void THSXJSEval(id webView, NSString *js, void (^handler)(id, NSError *)) {
    static THSXJSEvalIMP imp = NULL;
    static SEL sel = NULL;
    if (!imp) {
        Class wk = NSClassFromString(@"WKWebView");
        if (!wk) return;
        sel = NSSelectorFromString(@"evaluateJavaScript:completionHandler:");
        Method m = class_getInstanceMethod(wk, sel);
        if (!m) {
            THSXLog(@"WEB 找不到 evaluateJavaScript:completionHandler:");
            return;
        }
        imp = (THSXJSEvalIMP)method_getImplementation(m);
    }
    if (imp) imp(webView, sel, js, handler);
}

static NSArray<UIView *> *THSXFindWebViews(UIView *root) {
    Class wk = NSClassFromString(@"WKWebView");
    NSMutableArray<UIView *> *out = [NSMutableArray array];
    if (!wk || !root) return out;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    NSInteger guard = 0;
    while (stack.count && guard < 12000) {
        guard++;
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        if ([v isKindOfClass:wk]) {
            if (![out containsObject:v]) [out addObject:v];
            continue;   // webview 内部不用再挖
        }
        [stack addObjectsFromArray:v.subviews];
    }
    return out;
}

#pragma mark - 注入脚本

/// 幂等安装：找宫格容器并隐藏（CLEAN=0 时只标记不隐藏）
static NSString *THSXJSInstall(BOOL clean) {
    return [NSString stringWithFormat:
@"(function(){"
 "if(window.__thsxH5){return 'already';}"
 "window.__thsxH5=1;"
 "var CLEAN=%@;"
 "var TXT=['打新日历','ETF基金','同花顺热榜','大盘回顾','北交所','选股'];"
 "function tx(el){return (el.textContent||'').replace(/\\s+/g,'');}"
 "function rc(el){var r=el.getBoundingClientRect();return {w:Math.round(r.width),h:Math.round(r.height),y:Math.round(r.top+window.pageYOffset)};}"
 "function labels(){var out=[],all=document.querySelectorAll('*');"
 "for(var i=0;i<all.length;i++){var el=all[i];"
 "if(el.children&&el.children.length>2){continue;}"
 "var t=tx(el);if(!t||t.length>24){continue;}"
 "for(var j=0;j<TXT.length;j++){if(t===TXT[j]){var r=rc(el);if(r.w>8&&r.h>6&&r.h<80){out.push(el);}break;}}}"
 "return out;}"
 "function lca(a,b){var p=[],n;for(n=a;n;n=n.parentElement){p.push(n);}"
 "for(n=b;n;n=n.parentElement){if(p.indexOf(n)>=0){return n;}}return null;}"
 "function pick(){var ls=labels();if(ls.length<3){return null;}"
 "var node=ls[0];for(var i=1;i<ls.length;i++){var x=lca(node,ls[i]);if(x){node=x;}}"
 "var g=0;while(node&&node.parentElement&&g<4){"
 "var pr=node.parentElement.getBoundingClientRect(),nr=node.getBoundingClientRect();"
 "if(pr.height<=nr.height*2&&pr.width<=nr.width*1.15&&pr.height<500){node=node.parentElement;g++;}else{break;}}"
 "if(!node){return null;}var r=node.getBoundingClientRect();"
 "if(r.height>460||r.width<200){return null;}return node;}"
 "function apply(){var node=pick();if(!node){return 'no-node';}"
 "window.__thsxGrid=node;"
 "if(!CLEAN){return 'probe';}"
 "node.style.setProperty('display','none','important');"
 "node.setAttribute('data-thsx','grid');"
 "return 'hidden';}"
 "window.__thsxApply=apply;window.__thsxLast=apply();"
 "if(!window.__thsxT){window.__thsxT=setInterval(function(){try{window.__thsxLast=apply();}catch(e){}},1500);}"
 "return window.__thsxLast;"
 "})()", clean ? @"true" : @"false"];
}

/// 结构探测：文字锚点 + 祖先链 + 网格容器 + 滚动容器顶层子节点
static NSString *THSXJSDump(void) {
    return
@"(function(){"
 "var TXT=['打新日历','ETF基金','同花顺热榜','大盘回顾','北交所','选股','收盘点评','晚间复盘'];"
 "function tx(el){return (el.textContent||'').replace(/\\s+/g,'');}"
 "function nm(el){var c=(typeof el.className==='string')?el.className.trim().replace(/\\s+/g,'.'):'';"
 "return el.tagName.toLowerCase()+(el.id?('#'+el.id):'')+(c?('.'+c):'');}"
 "function rc(el){var r=el.getBoundingClientRect();"
 "return Math.round(r.width)+'x'+Math.round(r.height)+'@'+Math.round(r.top+window.pageYOffset);}"
 "function chain(el,max){var out=[],n=el,i=0;while(n&&i<max){out.push(nm(n)+' '+rc(n));n=n.parentElement;i++;}return out;}"
 "function deepest(t){var all=document.querySelectorAll('*');"
 "for(var i=0;i<all.length;i++){var el=all[i];"
 "if(el.children&&el.children.length>2){continue;}if(tx(el)===t){return el;}}return null;}"
 "var o={url:location.href,title:document.title,vw:innerWidth,vh:innerHeight,dpr:devicePixelRatio,"
 "scrollH:(document.scrollingElement||document.body).scrollHeight,ready:document.readyState,"
 "last:window.__thsxLast||'',targets:[],grid:null,top:[]};"
 "for(var k=0;k<TXT.length;k++){var el=deepest(TXT[k]);"
 "o.targets.push({t:TXT[k],found:el?1:0,chain:el?chain(el,7):[]});}"
 "if(window.__thsxGrid){o.grid={chain:chain(window.__thsxGrid,4),html:(window.__thsxGrid.outerHTML||'').slice(0,800)};}"
 "var sc=document.scrollingElement||document.body;"
 "for(var i=0;i<sc.children.length&&i<30;i++){var el=sc.children[i],cs=getComputedStyle(el);"
 "o.top.push(nm(el)+' '+rc(el)+' disp='+cs.display+' pos='+cs.position+' mt='+cs.marginTop+' mb='+cs.marginBottom);}"
 "if(document.body&&document.body.children.length<=30){"
 "for(var j=0;j<document.body.children.length;j++){var b=document.body.children[j],c2=getComputedStyle(b);"
 "o.top.push('body>'+nm(b)+' '+rc(b)+' disp='+c2.display+' pos='+c2.position);}}"
 "return JSON.stringify(o);"
 "})()";
}

static void THSXWriteDump(NSString *text) {
    if (!text.length) return;
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [doc stringByAppendingPathComponent:@"THSX"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    [text writeToFile:[dir stringByAppendingPathComponent:@"hq-dom.txt"]
           atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

#pragma mark - 巡检

+ (void)tick {
    UIWindow *key = THSXKeyWindow();
    if (!key) return;
    NSArray<UIView *> *webviews = THSXFindWebViews(key);
    if (webviews.count == 0) return;

    BOOL clean = [self shouldClean:@"grid"];
    NSString *install = THSXJSInstall(clean);

    gTick++;
    BOOL wantDump = (gTick % 3 == 1);

    for (UIView *wv in webviews) {
        THSXJSEval(wv, install, ^(id result, NSError *error) {
            if (error) {
                THSXLog(@"WEB 注入失败: %@", error.localizedDescription);
            } else if (result) {
                THSXLog(@"WEB 注入: %@", result);
            }
        });
        if (wantDump) {
            THSXJSEval(wv, THSXJSDump(), ^(id result, NSError *error) {
                if (!error && [result isKindOfClass:[NSString class]] && [result length] > 20) {
                    gLastDOM = result;
                    THSXWriteDump(result);
                }
            });
        }
    }
}

+ (void)startWatching {
    if (gWebTimer) return;
    gWebTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!gWebTimer) return;
    dispatch_source_set_timer(gWebTimer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                              (uint64_t)(2.0 * NSEC_PER_SEC),
                              (uint64_t)(0.3 * NSEC_PER_SEC));
    dispatch_source_set_event_handler(gWebTimer, ^{
        @autoreleasepool {
            [self tick];
        }
    });
    dispatch_resume(gWebTimer);
    THSXLog(@"WEB 巡检启动（H5 清理块：%@）", [[self cleanTokens] componentsJoinedByString:@","]);
}

#if THSX_DIAG

+ (NSString *)lastDOMDump {
    return gLastDOM.length ? gLastDOM : @"（还没抓到：请待在行情页 6 秒以上，或页面还没加载完）";
}

+ (NSString *)nativeDump {
    NSMutableString *sb = [NSMutableString string];
    UIWindow *key = THSXKeyWindow();
    if (!key) return @"拿不到 keyWindow\n";

    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:key];
    NSInteger guard = 0;
    UIView *hit = nil;
    while (stack.count && guard < 30000) {
        guard++;
        UIView *v = stack.lastObject;
        [stack removeLastObject];
        NSString *cls = NSStringFromClass([v class]);
        if ([cls containsString:@"MarketEssentials"] || [cls containsString:@"EssentialsDSL"]) {
            hit = v;
            break;
        }
        [stack addObjectsFromArray:v.subviews];
    }
    if (!hit) {
        [sb appendString:@"（没扫到 MarketEssentials 视图：可能不在行情页，或这块没渲染）\n"];
        return sb;
    }

    [sb appendFormat:@"类: %@  frame=%@\n", NSStringFromClass([hit class]), NSStringFromCGRect(hit.frame)];

    Class c = [hit class];
    NSInteger depth = 0;
    while (c && depth < 6) {
        unsigned int n = 0;
        Method *ms = class_copyMethodList(c, &n);
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (unsigned int i = 0; i < n; i++) {
            NSString *sn = NSStringFromSelector(method_getName(ms[i]));
            if ([sn rangeOfString:@"eight"].location != NSNotFound ||
                [sn rangeOfString:@"Size"].location != NSNotFound ||
                [sn rangeOfString:@"size"].location != NSNotFound ||
                [sn hasPrefix:@"dsl"] || [sn hasPrefix:@"DSL"] ||
                [sn containsString:@"frame"]) {
                [names addObject:sn];
            }
        }
        if (ms) free(ms);
        [sb appendFormat:@"  %@ (共 %u 个方法) 高度相关: %@\n", NSStringFromClass(c), n,
         names.count ? [names componentsJoinedByString:@", "] : @"（无）"];
        c = class_getSuperclass(c);
        depth++;
    }

    [sb appendString:@"  祖先链:\n"];
    UIView *cur = hit.superview;
    NSInteger up = 0;
    while (cur && up < 10) {
        [sb appendFormat:@"    ↑ %@ %@\n", THSXNameOf(cur), NSStringFromCGRect(cur.frame)];
        if ([cur isKindOfClass:[UITableViewCell class]] || [cur isKindOfClass:[UICollectionViewCell class]]) {
            [sb appendFormat:@"      宿主 cell 高度 = %.0f\n", cur.frame.size.height];
        }
        cur = cur.superview;
        up++;
    }

    NSMutableArray<NSString *> *rs = [NSMutableArray array];
    id r = hit;
    NSInteger rn = 0;
    while (r && rn < 10) {
        [rs addObject:THSXNameOf(r)];
        r = [r nextResponder];
        rn++;
    }
    [sb appendFormat:@"  responder: %@\n", [rs componentsJoinedByString:@" → "]];
    return sb;
}

#endif

@end
