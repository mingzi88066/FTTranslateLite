#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#include <string.h>
#import "FTEngine.h"
#import "FTConfig.h"

static void FTTranslateSelectionIMP(id self, SEL _cmd, id sender) {
    NSString *text = [FTEngine selectedTextOfResponder:(UIResponder *)self];
    if (text.length) {
        [FTEngine showPanelForText:text];
    }
}

static void FTInstallMenuItems(void) {
    UIMenuController *mc = [UIMenuController sharedMenuController];
    UIMenuItem *item = [[UIMenuItem alloc] initWithTitle:@"翻译" action:@selector(ftTranslateSelection:)];
    NSArray *items = mc.menuItems ?: @[];
    for (UIMenuItem *i in items) {
        if (i.action == @selector(ftTranslateSelection:)) return;
    }
    mc.menuItems = [items arrayByAddingObject:item];
}

static BOOL gReplaceAllowedCached = NO;
static BOOL gReplaceAllowedReady = NO;
static NSString *gReplaceAllowedBundle = nil;

static BOOL FTReplaceAllowed(void) {
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"";
    if (!gReplaceAllowedReady || ![bid isEqualToString:gReplaceAllowedBundle]) {
        gReplaceAllowedBundle = [bid copy];
        gReplaceAllowedCached = [FTConfig isBundleAllowed:bid];
        gReplaceAllowedReady = YES;
    }
    return gReplaceAllowedCached;
}

static void FTReplaceAllowInvalidate(CFNotificationCenterRef center, void *observer,
                                     CFStringRef name, const void *object,
                                     CFDictionaryRef userInfo) {
    gReplaceAllowedReady = NO;
}

%hook UILabel

- (void)didMoveToSuperview {
    %orig;
    [FTEngine attachLongPressToView:self];
}

// 替换功能：label 被设置为原文时，自动显示已保存的译文。
- (void)setText:(NSString *)text {
    NSString *final = text;
    if (final.length && FTReplaceAllowed() && ![FTEngine isInPanel:self]) {
        NSString *repl = [FTConfig replacementForText:final];
        if (repl.length) final = repl;
    }
    %orig(final);
}

%end

// SwiftUI 的文本由 DisplayList.CGDrawingView 直接绘制，不是 UILabel，而且它的父类
// 自己实现了 didMoveToSuperview，hook UIView 根本拦不到。
// 因此改为窗口级旁听长按手势：命中点用 hitTest 定位，再用几何+无障碍提取文字。
// 在窗口真正显示时补装一次，保证手势一定挂上（比只靠通知可靠）。
%hook UIWindow

- (void)makeKeyAndVisible {
    %orig;
    [FTEngine attachWindowLongPress:self];
}

%end

// 双保险：SwiftUI 的绘制视图用 didMoveToWindow 挂精准手势。
// （didMoveToSuperview 会被 SwiftUI 的 PlatformView 自己实现，hook 不到；
//  didMoveToWindow 被 override 的概率低很多。）
%hook UIView

- (void)didMoveToWindow {
    %orig;
    if (!self.window) return;
    const char *n = object_getClassName(self);
    if (n && strstr(n, "CGDrawingView")) {
        [FTEngine attachLongPressToView:self];
    }
}

%end

%hook UIMenuController

- (void)setMenuItems:(NSArray *)menuItems {
    NSMutableArray *items = [menuItems mutableCopy] ?: [NSMutableArray array];
    BOOL exists = NO;
    for (UIMenuItem *i in items) {
        if ([i isKindOfClass:[UIMenuItem class]] && i.action == @selector(ftTranslateSelection:)) {
            exists = YES;
            break;
        }
    }
    if (!exists) {
        [items addObject:[[UIMenuItem alloc] initWithTitle:@"翻译"
                                                    action:@selector(ftTranslateSelection:)]];
    }
    %orig(items);
}

%end

%hook UITextView

- (BOOL)canPerformAction:(SEL)action withSender:(id)sender {
    if (action == @selector(ftTranslateSelection:)) {
        return [FTEngine selectedTextOfResponder:self].length > 0;
    }
    return %orig;
}

- (void)buildMenuWithBuilder:(id)builder {
    %orig;
    if (![builder respondsToSelector:@selector(insertSiblingMenu:beforeMenuForIdentifier:)]) return;
    if ([FTEngine selectedTextOfResponder:self].length == 0) return;

    @try {
        __weak UITextView *weakSelf = self;
        UIAction *action = [UIAction actionWithTitle:@"翻译"
                                               image:[UIImage systemImageNamed:@"character.book.closed"]
                                          identifier:@"ft.translate.action"
                                             handler:^(UIAction *a) {
            __strong UITextView *strongSelf = weakSelf;
            if (!strongSelf) return;
            NSString *text = [FTEngine selectedTextOfResponder:strongSelf];
            if (text.length) [FTEngine showPanelForText:text];
        }];
        UIMenu *menu = [UIMenu menuWithTitle:@""
                                       image:nil
                                  identifier:@"ft.translate.menu"
                                     options:UIMenuOptionsDisplayInline
                                   children:@[action]];
        [builder insertSiblingMenu:menu beforeMenuForIdentifier:UIMenuStandardEdit];
    } @catch (NSException *e) {
    }
}

%end

%hook UITextField

- (BOOL)canPerformAction:(SEL)action withSender:(id)sender {
    if (action == @selector(ftTranslateSelection:)) {
        return [FTEngine selectedTextOfResponder:self].length > 0;
    }
    return %orig;
}

- (void)buildMenuWithBuilder:(id)builder {
    %orig;
    if (![builder respondsToSelector:@selector(insertSiblingMenu:beforeMenuForIdentifier:)]) return;
    if ([FTEngine selectedTextOfResponder:self].length == 0) return;

    @try {
        __weak UITextField *weakSelf = self;
        UIAction *action = [UIAction actionWithTitle:@"翻译"
                                               image:[UIImage systemImageNamed:@"character.book.closed"]
                                          identifier:@"ft.translate.action"
                                             handler:^(UIAction *a) {
            __strong UITextField *strongSelf = weakSelf;
            if (!strongSelf) return;
            NSString *text = [FTEngine selectedTextOfResponder:strongSelf];
            if (text.length) [FTEngine showPanelForText:text];
        }];
        UIMenu *menu = [UIMenu menuWithTitle:@""
                                       image:nil
                                  identifier:@"ft.translate.menu"
                                     options:UIMenuOptionsDisplayInline
                                   children:@[action]];
        [builder insertSiblingMenu:menu beforeMenuForIdentifier:UIMenuStandardEdit];
    } @catch (NSException *e) {
    }
}

%end

%ctor {
    @autoreleasepool {
        class_addMethod([UITextView class], @selector(ftTranslateSelection:),
                        (IMP)FTTranslateSelectionIMP, "v@:@");
        class_addMethod([UITextField class], @selector(ftTranslateSelection:),
                        (IMP)FTTranslateSelectionIMP, "v@:@");
        FTInstallMenuItems();

        // 若之前点过「一键全部关闭」，清掉那片 false，否则整套插件会静默失效
        [FTConfig migrateClearAllOffIfNeeded];

        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL, FTReplaceAllowInvalidate,
                                        CFSTR("cn.llld.fyllldprefs.changed"), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);

        [[NSNotificationCenter defaultCenter] addObserverForName:UIPasteboardChangedNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            [FTEngine handlePasteboardChange];
        }];

        // 窗口级长按：装到所有 window 上，新窗口出现时补装。
        // 不依赖具体视图类的 hook，因此 SwiftUI 自绘文本也能覆盖。
        [[NSNotificationCenter defaultCenter] addObserverForName:UIWindowDidBecomeKeyNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            if ([note.object isKindOfClass:[UIWindow class]]) {
                [FTEngine attachWindowLongPress:(UIWindow *)note.object];
            }
        }];
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidFinishLaunchingNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            [FTEngine installWindowLongPress];
        }];
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            [FTEngine installWindowLongPress];
        }];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [FTEngine installWindowLongPress];
        });
    }
}
