//
//  THSXSpeed.h
//  宿主 App 提速开关（开屏/页面广告拦截、隐藏首页预加载拦截、卡顿抓栈与冗余埋点关闭）
//
//  开关：Documents/THSX/speed.txt
//    默认（文件不存在）= ad + preload + apm 全开
//    可按行选配：ad / preload / apm；写 off 或空文件 = 全部关闭
//    全局急停 Documents/THSX/disable 存在时一律关闭
//

#import <Foundation/Foundation.h>

@interface THSXSpeed : NSObject

+ (NSArray<NSString *> *)enabledTokens;
+ (BOOL)blockAds;
+ (BOOL)blockHomePreload;
+ (BOOL)blockAPM;
+ (BOOL)autoLoginTrade;

@end
