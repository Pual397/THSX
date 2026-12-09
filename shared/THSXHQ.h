//
//  THSXHQ.h
//  行情页清理：去掉「收盘点评 / 大盘点评」卡片，以及「选股·打新日历·ETF基金·同花顺热榜…」功能宫格
//
//  开关：App 沙盒 Documents/THSX/hq-clean.txt
//    每行一个块：review（点评卡片）/ functions（功能宫格）
//    文件不存在 = 两块都清；文件里没有的块 = 保留；只写 off = 保持原样
//

#import <UIKit/UIKit.h>

@interface THSXHQ : NSObject

/// 当前生效的清理块（缓存 2s）
+ (NSArray<NSString *> *)cleanTokens;
+ (BOOL)shouldClean:(NSString *)block;

/// 一键开关（会重写 Documents/THSX/hq-clean.txt）
+ (void)setCleanEnabled:(BOOL)on;
+ (BOOL)anyCleanEnabled;

/// 安装 hook + 巡检（可重复调用，内部只装一次）
+ (void)startWatching;

/// 把点评卡留下的空白从原生 header 上切掉（同时要配合 THSXWeb 把 H5 的 #iosHead 改成同样高度）
/// 返回塌陷后的 header 高度（pt）；<=0 表示这次没处理
CGFloat THSXHQCollapseHeader(void);

#if THSX_DIAG
/// 诊断包专用：把当前行情页的结构（命中类、祖先链、表格行、HXHQ/DSL 视图）导成文本
+ (NSString *)scanReport;
#endif

@end
