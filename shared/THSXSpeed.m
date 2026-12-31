//
//  THSXSpeed.m
//

#import "THSXSpeed.h"
#import "THSXCore.h"

static NSArray<NSString *> *gSpeedTokens = nil;
static NSTimeInterval gSpeedTokensAt = 0;

static NSString *THSXSpeedConfigPath(void) {
    NSString *doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!doc) doc = NSTemporaryDirectory();
    return [[doc stringByAppendingPathComponent:@"THSX"] stringByAppendingPathComponent:@"speed.txt"];
}

@implementation THSXSpeed

+ (NSArray<NSString *> *)enabledTokens {
    if (THSXDisabled()) return @[];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (gSpeedTokens && now - gSpeedTokensAt < 2.0) return gSpeedTokens;

    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *content = [NSString stringWithContentsOfFile:THSXSpeedConfigPath()
                                                  encoding:NSUTF8StringEncoding
                                                     error:NULL];
    if (content == nil) {
        [out addObjectsFromArray:@[@"ad", @"preload", @"apm", @"autologin"]];
    } else {
        for (NSString *line in [content componentsSeparatedByString:@"\n"]) {
            NSString *t = [[line stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
            if (!t.length || [t hasPrefix:@"#"]) continue;
            if ([t isEqualToString:@"off"] || [t isEqualToString:@"none"] || [t isEqualToString:@"0"]) {
                [out removeAllObjects];
                break;
            }
            if ([t isEqualToString:@"all"]) {
                [out addObjectsFromArray:@[@"ad", @"preload", @"apm", @"autologin"]];
                continue;
            }
            if (![out containsObject:t]) [out addObject:t];
        }
    }
    gSpeedTokens = [out copy];
    gSpeedTokensAt = now;
    return gSpeedTokens;
}

+ (BOOL)blockAds {
    if (THSXDisabled()) return NO;
    return [[self enabledTokens] containsObject:@"ad"];
}

+ (BOOL)blockHomePreload {
    if (THSXDisabled()) return NO;
    return [[self enabledTokens] containsObject:@"preload"];
}

+ (BOOL)blockAPM {
    if (THSXDisabled()) return NO;
    return [[self enabledTokens] containsObject:@"apm"];
}

+ (BOOL)autoLoginTrade {
    if (THSXDisabled()) return NO;
    return [[self enabledTokens] containsObject:@"autologin"];
}

@end
