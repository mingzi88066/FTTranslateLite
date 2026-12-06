#import <UIKit/UIKit.h>

@interface FTPanelView : UIView

- (instancetype)initWithText:(NSString *)text;
- (void)show;
- (void)dismiss;

@property (nonatomic, copy) NSString *originalText;
// 长按来源 label（弱引用），点"替换"时把译文写回该 label
@property (nonatomic, weak) UILabel *sourceLabel;

@end
