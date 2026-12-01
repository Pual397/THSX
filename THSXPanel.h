//
//  THSXPanel.h
//  悬浮按钮 + 诊断面板
//

#import <UIKit/UIKit.h>

@interface THSXPanel : NSObject

+ (instancetype)shared;

/// 在 keyWindow 可用后安装悬浮球（可重复调用）
+ (void)installWhenReady;

- (void)showPanel;
- (void)hidePanel;

@end
