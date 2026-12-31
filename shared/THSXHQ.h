//
//  THSXHQ.h
//  行情页清理：把「收盘点评」卡片留下的整块区域收掉（原生 header 高度 + H5 顶部占位一起收）
//
//  开关：App 沙盒 Documents/THSX/hq-clean.txt
//    写 review = 清理；文件不存在也默认清理；写 off / 空文件 = 保持原样
//    （功能宫格的开关在 h5-clean.txt 的 grid）
//

#import <UIKit/UIKit.h>

@interface THSXHQ : NSObject

/// 当前生效的清理块（缓存 2s）
+ (NSArray<NSString *> *)cleanTokens;
+ (BOOL)shouldClean:(NSString *)block;

+ (BOOL)anyCleanEnabled;

#if THSX_DIAG
/// 一键开关（会重写 Documents/THSX/hq-clean.txt）—— 仅诊断面板使用
+ (void)setCleanEnabled:(BOOL)on;
#endif

/// 启动巡检（可重复调用，内部只起一个定时器）
+ (void)startWatching;

/// 卡片创建/出现时立即隐藏并收拢宿主 cell（<16ms，零视图树扫描）
+ (void)collapseImmediatelyForView:(UIView *)essView;

/// 把点评卡留下的空白从原生 header 上切掉（同时要配合 THSXWeb 把 H5 的 #iosHead 改成同样高度）
/// 返回塌陷后的 header 高度（pt）；<=0 表示这次没处理
CGFloat THSXHQCollapseHeader(void);

/// 同上，但通过 didChange 告知「本轮是否真的改过视图」——H5 侧据此判断能否跳过注入（稳态早退）
CGFloat THSXHQCollapseHeaderEx(BOOL *didChange);

#if THSX_DIAG
/// 诊断包专用：把当前行情页的结构（命中类、祖先链、表格行、HXHQ/DSL 视图）导成文本
+ (NSString *)scanReport;
#endif

@end
