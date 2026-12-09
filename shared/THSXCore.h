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

/// 全局急停：Documents/THSX/disable 存在时，所有模块一律不装 hook（装坏了用它救砖，不用卸载）
FOUNDATION_EXPORT BOOL THSXDisabled(void);

#ifndef THSXLog
#define THSXLog(fmt, ...) NSLog(@"[THSX] " fmt, ##__VA_ARGS__)
#endif

/// 版本号：改 control 的 Version 时一起改这里（只用于日志/导出报告，不影响安装）
#ifndef THSX_VERSION
#define THSX_VERSION @"1.15.0"
#endif
/// 编译时间戳，自动生成 —— 日志里有它就能对应到具体某次 CI 构建
#define THSX_BUILD_STAMP (__DATE__ " " __TIME__)
