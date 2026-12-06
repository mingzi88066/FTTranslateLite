#import <UIKit/UIKit.h>

@interface FTEngine : NSObject

+ (BOOL)isInPanel:(UIView *)view;
+ (void)attachLongPressToView:(UIView *)view;
+ (void)showPanelForText:(NSString *)text;
+ (void)showPanelForText:(NSString *)text sourceLabel:(UILabel *)label;
+ (void)handlePasteboardChange;
+ (void)setPasteboardSuppressed:(BOOL)suppressed;
+ (NSString *)selectedTextOfResponder:(UIResponder *)responder;

// 窗口级长按（覆盖 SwiftUI 等自绘文本，不依赖具体视图类）
+ (void)installWindowLongPress;
+ (void)attachWindowLongPress:(UIWindow *)window;

@end
