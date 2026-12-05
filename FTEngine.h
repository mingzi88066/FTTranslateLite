#import <UIKit/UIKit.h>

@interface FTEngine : NSObject

+ (void)attachLongPressToView:(UIView *)view;
+ (void)showPanelForText:(NSString *)text;
+ (void)handlePasteboardChange;
+ (void)setPasteboardSuppressed:(BOOL)suppressed;
+ (NSString *)selectedTextOfResponder:(UIResponder *)responder;

@end
