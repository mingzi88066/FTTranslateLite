#import <UIKit/UIKit.h>

@interface FTEngine : NSObject

+ (BOOL)isInPanel:(UIView *)view;
+ (void)attachLongPressToView:(UIView *)view;
+ (void)showPanelForText:(NSString *)text;
+ (void)showPanelForText:(NSString *)text sourceLabel:(UILabel *)label;
+ (void)handlePasteboardChange;
+ (void)setPasteboardSuppressed:(BOOL)suppressed;
+ (NSString *)selectedTextOfResponder:(UIResponder *)responder;

@end
