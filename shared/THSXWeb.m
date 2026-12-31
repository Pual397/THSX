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
//    - 注入的 JS 幂等（window.__thsxH2 标记）且页内自带 setInterval(apply,1500) 自愈，
//      所以原生只需要在「页面变了」的时候重装一次 —— 见下面的稳态早退。
//    - 找宫格的方式是「文字锚点 + 最低公共祖先」：命中 ≥3 个已知栏目文字才动手，
//      再往上最多爬 4 层（限宽 ≤1.15 倍、限高 <500），因此不会误伤整页。
//    - 删除用 display:none !important + 1.5s 重试，前端重渲染后仍然生效。
//    - 另外负责把页面顶部的原生卡占位 div#iosHead 收到实际高度（配合 THSXHQCollapseHeader）：
//      实测 #iosHead 1092 css px = 364pt，正好等于原生 header；卡只画到 243pt，差额就是那块空白。
//
//  稳态早退（1.14.0）：
//    原生轮询仍然每 2s 跑一次（原生检查是微秒级，不能省 —— 否则 App 改回 cell 高度就没人管），
//    但「跨进程注入 JS」只在页面真的变了时候发：主 webview 换了 / webview 数量变了 / 目标高度变了 /
//    原生这轮动过视图 / 上次注入失败。稳态下每 3 轮（≈6s）发一条极轻的心跳，
//    校验 window.__thsxH2 是否还在、#iosHead 高度是否被页面抢回去，异常就下一轮恢复全量。
//
//  安全边界：只改 DOM 样式，不删节点、不劫持请求、不改 App 数据结构。
//

#import "THSXWeb.h"
#import "THSXCore.h"
#import "THSXHQ.h"
#import "THSXTab.h"
#import <objc/message.h>
#import <objc/runtime.h>

static dispatch_source_t gWebTimer = nil;
static BOOL gHQActive = NO;
#if THSX_DIAG
static NSString *gLastDOM = nil;
static NSInteger gTick = 0;
#endif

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

static NSString *THSXWebViewURL(id wv) {
    @try {
        id u = [wv valueForKey:@"URL"];
        if ([u isKindOfClass:[NSURL class]]) return [(NSURL *)u absoluteString];
        if ([u isKindOfClass:[NSString class]]) return (NSString *)u;
    } @catch (NSException *e) { }
    return @"";
}

/// 有多个 WKWebView 时（行情页常有隐藏的几个），优先选真正加载 hqMarket 的那个
static UIView *THSXPrimaryWebView(NSArray<UIView *> *webviews) {
    UIView *best = nil;
    for (UIView *wv in webviews) {
        NSString *u = THSXWebViewURL(wv);
        if ([u rangeOfString:@"hqMarket"].location != NSNotFound) return wv;
        if (!best && u.length) best = wv;
    }
    if (best) return best;
    // 都没有 URL 信息：按面积挑最大的
    CGFloat area = 0;
    for (UIView *wv in webviews) {
        CGFloat a = wv.frame.size.width * wv.frame.size.height;
        if (a > area) { area = a; best = wv; }
    }
    return best;
}

#pragma mark - 注入脚本

/// 幂等安装 v2：把所有「含目标文字且可见」的元素各自上溯到卡片级容器，全部隐藏
static NSString *THSXJSInstall(BOOL clean) {
    return [NSString stringWithFormat:
@"(function(){"
 "if(window.__thsxH2){return 'already';}"
 "window.__thsxH2=1;"
 "var CLEAN=%@;"
 "var TXT=['打新日历','ETF基金','同花顺热榜','大盘回顾','北交所','选股'];"
 "function tx(e){return (e.textContent||'').replace(/\\s+/g,'');}"
 "function vis(e){var r=e.getBoundingClientRect();return r.width>8&&r.height>6&&r.height<90;}"
 "function labels(){var out=[],all=document.querySelectorAll('*'),i,j;"
 "for(i=0;i<all.length;i++){var e=all[i];"
 "if(e.children&&e.children.length>3){continue;}"
 "var t=tx(e);if(!t||t.length>20){continue;}"
 "for(j=0;j<TXT.length;j++){if(t.indexOf(TXT[j])>=0){if(vis(e)){out.push(e);}break;}}}"
 "return out;}"
 "function cardOf(e){var n=e,g=0;"
 "while(n&&n.parentElement&&g<8){var r=n.getBoundingClientRect();"
 "if(r.height>=48&&r.height<=480&&r.width>=innerWidth*0.45){return n;}"
 "n=n.parentElement;g++;}return null;}"
 "function apply(){var ls=labels();if(ls.length<3){return 'labels='+ls.length;}"
 "var cards=[],i,c;"
 "for(i=0;i<ls.length;i++){c=cardOf(ls[i]);if(c&&cards.indexOf(c)<0){cards.push(c);}}"
 "if(!cards.length){return 'no-card';}"
 "window.__thsxCards=cards;"
 "if(!CLEAN){return 'probe='+cards.length;}"
 "for(i=0;i<cards.length;i++){cards[i].style.setProperty('display','none','important');"
 "cards[i].setAttribute('data-thsx','grid');}"
 "return 'hidden='+cards.length+' labels='+ls.length;}"
 "var st=document.getElementById('thsx-style');"
 "if(!st){st=document.createElement('style');st.id='thsx-style';document.head.appendChild(st);}"
 "st.textContent=CLEAN?'#applications,.applications-container,.applications-content{display:none!important}':'';"
 "window.__thsxApply=apply;window.__thsxLast=apply();"
 "if(!window.__thsxMO&&typeof MutationObserver!=='undefined'&&document.body){"
 "var pend=null;"
 "window.__thsxMO=new MutationObserver(function(){"
 "if(pend){return;}"
 "pend=setTimeout(function(){pend=null;try{window.__thsxLast=apply();}catch(e){}},350);"
 "});"
 "window.__thsxMO.observe(document.body,{childList:true,subtree:true});}"
 "return window.__thsxLast;"
 "})()", clean ? @"true" : @"false"];
}

/// 结构探测 v2：文字命中（模糊） + 已隐藏的卡 + 屏幕取样(elementFromPoint) + section 子节点
/// 仅诊断版编译（功能版不需要，省一次全树遍历）
#if THSX_DIAG
static NSString *THSXJSDump(void) {
    return
@"(function(){"
 "var TXT=['打新日历','ETF基金','同花顺热榜','大盘回顾','北交所','选股','收盘点评','晚间复盘'];"
 "function tx(e){return (e.textContent||'').replace(/\\s+/g,'');}"
 "function nm(e){var c=(typeof e.className==='string')?e.className.trim().replace(/\\s+/g,'.'):'';"
 "return e.tagName.toLowerCase()+(e.id?('#'+e.id):'')+(c?('.'+c):'');}"
 "function rc(e){var r=e.getBoundingClientRect();"
 "return Math.round(r.width)+'x'+Math.round(r.height)+'@'+Math.round(r.top+window.pageYOffset);}"
 "function chain(e,max){var out=[],n=e,i=0;while(n&&i<max){out.push(nm(n)+' '+rc(n));n=n.parentElement;i++;}return out;}"
 "var vw=innerWidth,vh=innerHeight,i,k,e,t,cs;"
 "var o={url:location.href,title:document.title,vw:vw,vh:vh,dpr:devicePixelRatio,"
 "scrollH:(document.scrollingElement||document.body).scrollHeight,ready:document.readyState,"
 "last:window.__thsxLast||'',hits:[],cards:[],map:[],sec:[],apps:[]};"
 "var all=document.querySelectorAll('*');"
 "for(k=0;k<TXT.length;k++){var arr=[];"
 "for(i=0;i<all.length&&arr.length<4;i++){e=all[i];"
 "if(e.children&&e.children.length>3){continue;}"
 "t=tx(e);if(!t||t.length>20){continue;}"
 "if(t.indexOf(TXT[k])>=0){var r=e.getBoundingClientRect();"
 "arr.push({vis:(r.width>8&&r.height>6)?1:0,c:chain(e,5)});}}"
 "o.hits.push({t:TXT[k],n:arr.length,items:arr});}"
 "if(window.__thsxCards){for(i=0;i<window.__thsxCards.length;i++){o.cards.push(chain(window.__thsxCards[i],3));}}"
 "for(var y=60;y<vh;y+=110){var row=[];"
 "for(var x=80;x<vw;x+=300){e=document.elementFromPoint(x,y);"
 "row.push(e?(nm(e)+'「'+tx(e).slice(0,10)+'」'):'-');}"
 "o.map.push('y'+y+' '+row.join(' | '));}"
 "var sc=document.querySelector('#lazy_scroll')||document.body;"
 "for(i=0;i<sc.children.length&&i<28;i++){e=sc.children[i];cs=getComputedStyle(e);"
 "o.sec.push(nm(e)+' '+rc(e)+' '+cs.display);}"
 "o.app=[],o.spacer=[];"
 "var ap=document.querySelector('#app');"
 "if(ap){for(i=0;i<ap.children.length&&i<24;i++){e=ap.children[i];cs=getComputedStyle(e);"
 "o.app.push(nm(e)+' '+rc(e)+' '+cs.display);}"
 "var walk=function(box,d){if(!box||d>3)return;for(var j=0;j<box.children.length;j++){"
 "var c=box.children[j],r=c.getBoundingClientRect(),t=tx(c);"
 "if(r.height>=80&&t.length===0&&o.spacer.length<16){o.spacer.push(nm(c)+' h='+Math.round(r.height)+' y='+Math.round(r.top+window.pageYOffset));}"
 "walk(c,d+1);}};"
 "walk(ap,0);}"
 "for(i=0;i<all.length&&o.apps.length<14;i++){e=all[i];"
 "var id=e.id||'',cl=(typeof e.className==='string')?e.className:'';"
 "if((id+cl).toLowerCase().indexOf('applications')>=0){"
 "o.apps.push(nm(e)+' '+rc(e)+' '+getComputedStyle(e).display);}}"
 "return JSON.stringify(o);"
 "})()";
}
#endif

#if THSX_DIAG
static void THSXWriteDump(NSString *text) {
    if (!text.length) return;
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [doc stringByAppendingPathComponent:@"THSX"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    [text writeToFile:[dir stringByAppendingPathComponent:@"hq-dom.txt"]
           atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}
#endif

/// 把 H5 顶部给原生卡预留的占位（div#iosHead）改成指定 pt 高。
/// 实测 1092 css px = 364pt（页面 viewport 宽 1290 = 430pt × 3），所以 pt→px 用 innerWidth/vwPt 换算。
static NSString *THSXJSCollapseHead(CGFloat pt, CGFloat vwPt) {
    if (pt <= 0 || vwPt <= 0) return nil;
    return [NSString stringWithFormat:
@"(function(){var h=document.getElementById('iosHead');if(!h){return 'nohead';}"
 "var r=innerWidth/%.2f,px=Math.round(%.1f*r);"
 "var cur=parseFloat(getComputedStyle(h).height)||0;"
 "if(Math.abs(cur-px)<2){return 'head=ok';}"
 "h.style.setProperty('height',px+'px','important');"
 "window.__thsxHead=px;"
 "return 'head '+Math.round(cur)+'->'+px;})()", vwPt, pt];
}

#pragma mark - 巡检

// 稳态早退：页面自己已经用 setInterval 维持宫格清理，原生轮询的唯一价值是「页面重载后重新装上」。
// 所以只要页面没变化（同一个 webview、目标高度没变、原生这轮没改过视图），就一次跨进程调用都不发，
// 每 3 轮（≈6s）才发一条极轻的心跳做校验；心跳发现标记丢了/高度被重置，下一轮立刻恢复全量注入。
static __weak UIView *gSteadyWV = nil;
static CGFloat gSteadyPt = 0;
static NSUInteger gSteadyCount = 0;
static BOOL gSteadyClean = NO;
static NSInteger gIdleRuns = 0;
static BOOL gForceFull = YES;

// 计数（仅诊断包：用来看稳态到底省了多少次跨进程调用）
#if THSX_DIAG
static NSInteger gFullRuns = 0;
static NSInteger gBeats = 0;
static NSInteger gSkips = 0;
#define THSX_WEB_STAT(stmt) stmt
#else
#define THSX_WEB_STAT(stmt)
#endif

/// 心跳：确认页面内的注入标记还在、#iosHead 还是我们要的高度；被页面改回去就顺手改回来。
/// 返回 'ok…' = 一切正常；其它值 = 需要恢复全量注入。
static NSString *THSXJSHeartbeat(CGFloat pt, CGFloat vwPt) {
    if (pt <= 0 || vwPt <= 0) return nil;
    return [NSString stringWithFormat:
@"(function(){"
 "if(!window.__thsxH2){return 'reload';}"
 "var h=document.getElementById('iosHead');if(!h){return 'nohead';}"
 "var r=innerWidth/%.2f,px=Math.round(%.1f*r);"
 "var cur=parseFloat(getComputedStyle(h).height)||0;"
 "if(Math.abs(cur-px)>=2){h.style.setProperty('height',px+'px','important');"
 "window.__thsxHead=px;return 'fix';}"
 "return 'ok';})()", vwPt, pt];
}

+ (void)resetSteady {
    gSteadyWV = nil;
    gSteadyPt = 0;
    gSteadyCount = 0;
    gSteadyClean = NO;
    gIdleRuns = 0;
    gForceFull = YES;
}

+ (BOOL)shouldRunOnCurrentTab {
    if ([THSXTab isCurrentTabContaining:@"自选"] || [THSXTab isCurrentTabContaining:@"交易"]) {
        return NO;
    }
    return YES;
}

+ (void)tick {
    if (![self shouldRunOnCurrentTab]) {
        [self setHQActive:NO];
        return;
    }
    UIWindow *key = THSXKeyWindow();
    if (!key) { [self resetSteady]; return; }
    NSArray<UIView *> *webviews = THSXFindWebViews(key);
    if (webviews.count == 0) { [self resetSteady]; return; }

    UIView *primary = THSXPrimaryWebView(webviews);
    BOOL changed = NO;
    CGFloat target = THSXHQCollapseHeaderEx(&changed);

    // 宫格：h5-clean.txt 的 grid 为主；hq-clean.txt 里旧的 functions 仍兼容
    BOOL clean = [self shouldClean:@"grid"] || [THSXHQ shouldClean:@"functions"];

    BOOL steady = (primary != nil && primary == gSteadyWV &&
                   webviews.count == gSteadyCount &&
                   clean == gSteadyClean &&
                   target > 0 && fabs(target - gSteadyPt) < 0.5 &&
                   !changed && !gForceFull);

    if (steady) {
        gIdleRuns++;
        if (gIdleRuns % 3 != 0) { THSX_WEB_STAT(gSkips++); return; }   // 静默轮：不发任何 JS
        NSString *beat = THSXJSHeartbeat(target, primary.bounds.size.width);
        if (!beat) return;
        THSX_WEB_STAT(gBeats++);
        THSXJSEval(primary, beat, ^(id result, NSError *error) {
            BOOL ok = !error && [result isKindOfClass:[NSString class]] && [result hasPrefix:@"ok"];
            if (!ok) {
                gForceFull = YES;
                THSXLog(@"WEB 心跳异常(%@) → 恢复全量注入",
                        result ?: error.localizedDescription);
            }
        });
#if THSX_DIAG
        // 诊断版：心跳轮顺便抓一份 DOM，保持诊断行为不变
        THSXJSEval(primary, THSXJSDump(), ^(id result, NSError *error) {
            if (!error && [result isKindOfClass:[NSString class]] && [result length] > 20) {
                gLastDOM = result;
                THSXWriteDump(result);
            }
        });
#endif
        return;
    }

    // ---------- 非稳态：全量注入 ----------
    NSString *install = THSXJSInstall(clean);
    THSX_WEB_STAT(gFullRuns++);

    // 原生卡区塌陷：点评卡摘掉后 header 仍按 364 留白，这里把原生 cell 和 H5 的 #iosHead 一起收到 243
    NSString *headJS = nil;
    if (target > 0 && primary) {
        headJS = THSXJSCollapseHead(target, primary.bounds.size.width);
    }

#if THSX_DIAG
    // 仅诊断版：每 3 轮（约 6s）抓一次 DOM 快照写盘。功能版从不开这个（全树遍历 + 写文件）。
    gTick++;
    BOOL wantDump = (gTick % 3 == 1);
#endif

    gSteadyWV = primary;
    gSteadyPt = target;
    gSteadyCount = webviews.count;
    gSteadyClean = clean;
    gIdleRuns = 0;
    gForceFull = NO;

    for (UIView *wv in webviews) {
        THSXJSEval(wv, install, ^(id result, NSError *error) {
            if (error) {
                // 只有主 webview 失败才重来。页面里常有几个 about:blank 之类的空壳，
                // 对它们注入永远报错，若也置 gForceFull 就永远进不了稳态。
                if (wv == primary) gForceFull = YES;
                THSXLog(@"WEB 注入失败: %@", error.localizedDescription);
            } else if (result) {
                THSXLog(@"WEB 注入: %@", result);
            }
        });
        if (headJS && wv == primary) {
            THSXJSEval(wv, headJS, ^(id result, NSError *error) {
                if (error) gForceFull = YES;
                else if (result) THSXLog(@"WEB 占位: %@", result);
            });
        }
#if THSX_DIAG
        if (wantDump && wv == primary) {
            THSXJSEval(wv, THSXJSDump(), ^(id result, NSError *error) {
                if (!error && [result isKindOfClass:[NSString class]] && [result length] > 20) {
                    gLastDOM = result;
                    THSXWriteDump(result);
                }
            });
        }
#endif
    }
}

+ (void)stopTimer {
    if (gWebTimer) {
        dispatch_source_cancel(gWebTimer);
        gWebTimer = nil;
    }
    [self resetSteady];
}

+ (void)installEarlyScriptOnConfig:(id)configuration {
    if (THSXDisabled() || !configuration) return;
    BOOL cleanGrid = [self shouldClean:@"grid"] || [THSXHQ shouldClean:@"functions"];
    BOOL cleanReview = [THSXHQ shouldClean:@"review"];
    if (!cleanGrid && !cleanReview) return;

    static const void *kEarlyScriptKey = &kEarlyScriptKey;
    if (objc_getAssociatedObject(configuration, kEarlyScriptKey)) return;

    SEL selUCC = NSSelectorFromString(@"userContentController");
    if (![configuration respondsToSelector:selUCC]) return;
    id ucc = ((id (*)(id, SEL))objc_msgSend)(configuration, selUCC);
    if (!ucc) return;

    Class scriptCls = NSClassFromString(@"WKUserScript");
    SEL selInit = NSSelectorFromString(@"initWithSource:injectionTime:forMainFrameOnly:");
    SEL selAdd = NSSelectorFromString(@"addUserScript:");
    if (!scriptCls || ![ucc respondsToSelector:selAdd]) return;

    // DocumentStart(0) 注入：仅在 hqMarket 页面生效，首帧绘制前直接藏掉宫格与收拢 #iosHead，零闪烁、零额外轮询
    NSString *css = cleanGrid
        ? @"#applications,.applications-container,.applications-content{display:none!important}"
        : @"";
    NSString *src = [NSString stringWithFormat:
@"(function(){"
 "if(!location||!location.href||location.href.indexOf('hqMarket')<0){return;}"
 "var css='%@';"
 "if(css){"
 "var st=document.createElement('style');st.id='thsx-early-style';st.textContent=css;"
 "(document.head||document.documentElement).appendChild(st);}"
 "})();", css];

    id allocObj = ((id (*)(id, SEL))objc_msgSend)((id)scriptCls, @selector(alloc));
    if (![allocObj respondsToSelector:selInit]) return;
    id script = ((id (*)(id, SEL, NSString *, NSInteger, BOOL))objc_msgSend)(allocObj, selInit, src, 0, YES);
    if (!script) return;
    ((void (*)(id, SEL, id))objc_msgSend)(ucc, selAdd, script);
    objc_setAssociatedObject(configuration, kEarlyScriptKey, @(YES), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    THSXLog(@"WEB 已装载 DocumentStart 首帧隐藏脚本");
}

+ (void)startTimerIfNeeded {
    if (gWebTimer) return;
    gWebTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!gWebTimer) return;
    dispatch_source_set_timer(gWebTimer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)),
                              (uint64_t)(1.5 * NSEC_PER_SEC),
                              (uint64_t)(0.1 * NSEC_PER_SEC));
    dispatch_source_set_event_handler(gWebTimer, ^{
        @autoreleasepool {
            [self tick];
        }
    });
    dispatch_resume(gWebTimer);
}

+ (void)setHQActive:(BOOL)active {
    if (THSXDisabled()) {
        gHQActive = NO;
        [self stopTimer];
        return;
    }
    if (gHQActive == active && ((active && gWebTimer != nil) || (!active && gWebTimer == nil))) {
        return;
    }
    gHQActive = active;
    if (active) {
        [self startTimerIfNeeded];
    } else {
        [self stopTimer];
    }
}

+ (void)syncWithCurrentTab {
    [self setHQActive:[self shouldRunOnCurrentTab]];
}

+ (void)startWatching {
    if (THSXDisabled()) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self syncWithCurrentTab];
    });
    THSXLog(@"WEB 按需巡检就绪（H5 清理块：%@）", [[self cleanTokens] componentsJoinedByString:@","]);
}

#if THSX_DIAG

// 状态摘要：仅诊断包（功能包不带任何取证代码）
+ (NSString *)idleDump {
    BOOL steady = (gSteadyWV != nil && !gForceFull);
    return [NSString stringWithFormat:
            @"稳态=%@（%@）  全量注入 %ld 次 / 心跳 %ld 次 / 静默 %ld 轮  连续稳态 %ld 轮\n"
            @"说明：稳态下每 2s 只做原生检查、不发 JS；每 3 轮(≈6s)一次心跳校验。\n",
            steady ? @"是" : @"否",
            gForceFull ? @"强制重装待命" : (gSteadyWV ? @"同一页面且已对齐" : @"还没装过 / 换了页面"),
            (long)gFullRuns, (long)gBeats, (long)gSkips, (long)gIdleRuns];
}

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
