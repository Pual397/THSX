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

/// 弹出系统分享菜单（AirDrop / 存储到「文件」/ 发微信 等）
+ (void)shareFileAtPath:(NSString *)path;

@end
