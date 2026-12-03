//
//  THSXDiag.h
//  同花顺至尊版 诊断插件：事件环形缓冲 + 现场快照 + 类结构导出
//

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>

#define THSX_VERSION @"1.5.0"

typedef NS_ENUM(NSInteger, THSXScope) {
    THSXScopeFull = 0,      // 全量：窗口 + VC 链 + 底栏 + 完整视图层级
    THSXScopeTabBar = 1,    // 只抓底栏相关
};

@interface THSXDiag : NSObject

/// 记一条事件（带时间戳，写进 400 条环形缓冲）
+ (void)event:(NSString *)fmt, ...;
+ (NSString *)eventsText:(NSInteger)limit;
+ (void)clearEvents;

/// 取当前 app 的 keyWindow（跳过本插件自己的窗口）
+ (UIWindow *)keyWindow;
+ (NSArray<UIWindow *> *)appWindows;

/// 现场快照
+ (NSString *)snapshotScope:(THSXScope)scope;

/// 类结构 dump：按类名关键字（不区分大小写，空=全部）
+ (NSString *)classDumpForKeyword:(NSString *)keyword maxClasses:(NSInteger)max;

/// 底栏专项：TabBarControllerEx 的 custom 模式 / viewControllers / items / 自绘底栏视图
+ (NSString *)tabBarReport;

/// 行情/DSL 页面卡片清单（每个 CardContainer 的位置、高度、文本）
+ (NSString *)dslCardsText;

/// 布局/主题专项：页面高度、滚动视图 inset、底栏视图与格子 frame、主题亮度
+ (NSString *)layoutReport;

/// 写 Documents/THSX/<name>-<时间戳>.txt，并复制到剪贴板；返回文件路径
+ (NSString *)saveAndCopy:(NSString *)text name:(NSString *)name;

+ (NSString *)documentsDir;

@end

/// 显示用类名：Swift 类名 _TtC8HXTabBar8HXTabBar -> HXTabBar.HXTabBar
FOUNDATION_EXPORT NSString *THSXDisplayName(NSString *rawClass);
FOUNDATION_EXPORT NSString *THSXNameOf(id obj);

/// 把 ObjC type encoding 解成人能读的签名
FOUNDATION_EXPORT NSString *THSXMethodSignature(BOOL isClassMethod, const char *selName, const char *types);

#define THSXLog(fmt, ...) do { [THSXDiag event:(fmt), ##__VA_ARGS__]; } while (0)
