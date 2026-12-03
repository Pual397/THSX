//
//  THSXCore.h
//  干净版公共小工具（无任何抓取/诊断能力）
//

#import <UIKit/UIKit.h>

FOUNDATION_EXPORT NSString *THSXDisplayName(NSString *rawClass);
FOUNDATION_EXPORT NSString *THSXNameOf(id obj);

/// 取当前 App 的 keyWindow（排除键盘窗口、推送窗口、插件自己的窗口）
FOUNDATION_EXPORT UIWindow *THSXKeyWindow(void);
FOUNDATION_EXPORT NSArray<UIWindow *> *THSXAppWindows(void);

FOUNDATION_EXPORT UIViewController *THSXFindTabController(UIViewController *vc, NSInteger depth);

#ifndef THSXLog
#define THSXLog(fmt, ...) NSLog(@"[THSX] " fmt, ##__VA_ARGS__)
#endif
