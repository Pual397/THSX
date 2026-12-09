//
//  THSXCore.m
//

#import "THSXCore.h"

NSString *THSXDisplayName(NSString *rawClass) {
    if (![rawClass isKindOfClass:[NSString class]] || rawClass.length == 0) return @"?";
    if (![rawClass hasPrefix:@"_Tt"]) return rawClass;

    NSMutableString *out = [NSMutableString string];
    NSUInteger i = 3;
    NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
    while (i < rawClass.length && ![digits characterIsMember:[rawClass characterAtIndex:i]]) i++;
    while (i < rawClass.length) {
        NSUInteger j = i;
        while (j < rawClass.length && [digits characterIsMember:[rawClass characterAtIndex:j]]) j++;
        NSInteger len = [[rawClass substringWithRange:NSMakeRange(i, j - i)] integerValue];
        if (len <= 0 || j + (NSUInteger)len > rawClass.length) break;
        if (out.length) [out appendString:@"."];
        [out appendString:[rawClass substringWithRange:NSMakeRange(j, (NSUInteger)len)]];
        i = j + (NSUInteger)len;
    }
    return out.length ? out : rawClass;
}

NSString *THSXNameOf(id obj) {
    if (!obj) return @"nil";
    return THSXDisplayName(NSStringFromClass([obj class]));
}

static BOOL THSXIsOwnWindow(UIWindow *w) {
    return (w.tag & 0xFFFF0000) == 0x7B5D0000;
}

NSArray<UIWindow *> *THSXAppWindows(void) {
    NSMutableArray<UIWindow *> *out = [NSMutableArray array];
    for (UIWindow *w in [UIApplication sharedApplication].windows) {
        if (!THSXIsOwnWindow(w)) [out addObject:w];
    }
    return out;
}

UIWindow *THSXKeyWindow(void) {
    UIApplication *app = [UIApplication sharedApplication];
    NSMutableArray<UIWindow *> *candidates = [NSMutableArray array];
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in app.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            [candidates addObjectsFromArray:((UIWindowScene *)scene).windows];
        }
    }
    if (candidates.count == 0) [candidates addObjectsFromArray:app.windows];

    UIWindow *fallback = nil;
    for (UIWindow *w in candidates) {
        if (THSXIsOwnWindow(w) || w.hidden) continue;
        NSString *rootName = THSXNameOf(w.rootViewController).lowercaseString;
        if ([rootName containsString:@"inputwindow"] ||
            [rootName containsString:@"texteffects"] ||
            [rootName containsString:@"editingoverlay"] ||
            [rootName containsString:@"pushwindow"]) continue;
        if (w.windowLevel == UIWindowLevelNormal) {
            if (w.isKeyWindow) return w;
            if (!fallback) fallback = w;
        }
    }
    if (fallback) return fallback;
    for (UIWindow *w in candidates) {
        if (THSXIsOwnWindow(w) || w.hidden) continue;
        return w;
    }
    return nil;
}

UIViewController *THSXFindTabController(UIViewController *vc, NSInteger depth) {
    if (!vc || depth > 10) return nil;
    if ([vc isKindOfClass:NSClassFromString(@"TabBarControllerEx")]) return vc;
    if ([vc isKindOfClass:[UITabBarController class]]) return vc;
    for (UIViewController *child in vc.childViewControllers) {
        UIViewController *r = THSXFindTabController(child, depth + 1);
        if (r) return r;
    }
    return nil;
}

BOOL THSXDisabled(void) {
    static NSInteger cached = -1;
    static NSTimeInterval at = 0;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (cached >= 0 && now - at < 1.0) return cached == 1;
    at = now;
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *path = doc ? [doc stringByAppendingPathComponent:@"THSX/disable"] : nil;
    cached = (path && [[NSFileManager defaultManager] fileExistsAtPath:path]) ? 1 : 0;
    return cached == 1;
}
