//
//  THSXDetailProbe.h
//  诊断包专用：股票详情页「底部空白」自动探针
//
//  背景：偶发点进详情页时，底栏下方（homebar 位置）出现一块空白，内容被挤压。
//  现象偶发、手动抓现场时往往已经消失，所以这里在诊断包里做持续采样：
//    · 只在窗口里出现「下单」按钮（= 详情页）时工作
//    · 每 0.8s 覆盖写一份 Documents/THSX/detail-live.txt（当前详情页布局全貌）
//    · 一旦检测到可疑（底栏被抬高 / 透明底栏仍覆盖底部 / 详情页滚动视图被塞了 83pt 余量），
//      立刻写一份 detail-gap-<时间>.txt 留档
//  诊断包独有，clean 包不编译本文件。
//

#import <UIKit/UIKit.h>

@interface THSXDetailProbe : NSObject

/// 启动采样（可重复调用，内部只起一个定时器）
+ (void)startWatching;

/// 立即生成当前详情页的报告文本（不在详情页时返回一行提示）
+ (NSString *)snapshot;

/// 立即写盘并返回文件路径（面板「详情探测」按钮用）
+ (NSString *)captureNow;

@end
