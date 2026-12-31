//
//  THSXGroupDrawer.h
//  自选左侧分组抽屉（GroupDrawerViewController）：
//    1) 永久置顶：在长按进入的分组编辑界面里，于原生「置顶」按钮旁并列新增「图钉」按钮，
//       点击切换永久置顶（存入 Documents/THSX/pin-groups.txt），重启/云端同步不丢失。
//    2) 自适应双列：浏览态下短名分组自动一行两个、长名独占一行（进入编辑态自动恢复单列）；
//       可用 Documents/THSX/drawer-grid.txt 写 off 随时切回单列。
//

#import <UIKit/UIKit.h>

@interface THSXGroupDrawer : NSObject

+ (NSArray<NSString *> *)pinnedNames;
+ (BOOL)isPinned:(NSString *)name;
+ (BOOL)togglePin:(NSString *)name;
+ (BOOL)isTwoColumnEnabled;

/// 编辑态：在 moveToFrontButton 旁放置「图钉」按钮；浏览态：给已置顶行加 📌 标记
+ (void)layoutEditableCell:(UITableViewCell *)cell;

/// 数据层重排：拦截 updateAllWatchListGroups:，把永久置顶的分组排到最前
+ (id)reorderGroupsPayload:(id)groups forDrawerVC:(UIViewController *)vc;

/// 通用分组模型数组重排（适用于 HXWatchlistGroupProvider / UGCImpl / ListenerManager）
+ (id)reorderGroupModels:(id)groups;

/// 抽屉是否在编辑态
+ (BOOL)isDrawerInEditMode:(UIViewController *)vc tableView:(UITableView *)tv;

/// 是否对指定 section 启用自适应双列（并建立/更新 visualRow -> origIndex 映射）
+ (NSInteger)visualRowCountForDrawerVC:(UIViewController *)vc
                             tableView:(UITableView *)tv
                               section:(NSInteger)section
                             origCount:(NSInteger)origCount;

/// 构造视觉行 Cell（双列拼装 THSXDrawerPairCell；单列直接返回原生 cell + 置顶标记）
+ (UITableViewCell *)cellForDrawerVC:(UIViewController *)vc
                           tableView:(UITableView *)tv
                           indexPath:(NSIndexPath *)visualIP
                           origBlock:(UITableViewCell *(^)(NSIndexPath *origIP))origCellBlock
                         selectBlock:(void (^)(NSIndexPath *origIP))selectBlock;

/// 视觉行高度（双列行紧凑 44pt；单列走原生）
+ (CGFloat)heightForDrawerVC:(UIViewController *)vc
                   tableView:(UITableView *)tv
                   indexPath:(NSIndexPath *)visualIP
                  origHeight:(CGFloat (^)(NSIndexPath *origIP))origHeightBlock;

/// 映射视觉行点击到真实 origIndexPath（返回 YES 表示已处理，调用方无需再转发）
+ (BOOL)handleDidSelectForDrawerVC:(UIViewController *)vc
                         tableView:(UITableView *)tv
                         indexPath:(NSIndexPath *)visualIP
                       selectBlock:(void (^)(NSIndexPath *origIP))selectBlock;

/// 清空某个抽屉 VC 的视觉行缓存（在 reload / 切 tab / 置顶变更时调用）
+ (void)invalidateLayoutForDrawerVC:(UIViewController *)vc;

@end
