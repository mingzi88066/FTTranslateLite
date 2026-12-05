#import <UIKit/UIKit.h>

@interface FTPanelView : UIView

- (instancetype)initWithText:(NSString *)text;
- (void)show;
- (void)dismiss;

@property (nonatomic, copy) NSString *originalText;

@end
