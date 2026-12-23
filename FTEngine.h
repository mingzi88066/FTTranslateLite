#import <UIKit/UIKit.h>

@interface FTEngine : NSObject

+ (BOOL)isInPanel:(UIView *)view;
+ (void)attachLongPressToView:(UIView *)view;
+ (void)showPanelForText:(NSString *)text;
+ (void)showPanelForText:(NSString *)text sourceLabel:(UILabel *)label;
+ (void)handlePasteboardChange;
+ (void)primePasteboard;
+ (void)markActive;
+ (void)setPasteboardSuppressed:(BOOL)suppressed;
+ (void)dismissPanel;
+ (NSString *)selectedTextOfResponder:(UIResponder *)responder;

// 窗口级长按（覆盖 SwiftUI 等自绘文本，不依赖具体视图类）
+ (void)installWindowLongPress;
+ (void)attachWindowLongPress:(UIWindow *)window;

// 在窗口里找显示着这段文字的 UILabel（“替换”用）
+ (UILabel *)labelWithText:(NSString *)text inWindow:(UIWindow *)window;

@end
