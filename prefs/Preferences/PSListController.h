#import <UIKit/UIKit.h>

// 最小声明，仅用于编译期。运行时由 PreferenceLoader / Preferences.framework 提供实现。
@interface PSListController : UITableViewController {
@protected
    NSArray *_specifiers;
}
- (NSArray *)loadSpecifiersFromPlistName:(NSString *)name target:(id)target;
- (NSArray *)specifiers;
- (void)setSpecifiers:(NSArray *)specifiers;
@end
