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

// SwiftUI 的文本由 DisplayList.CGDrawingView 直接绘制，不是 UILabel。
// 在这些视图出现时挂长按手势，文字由 FTEngine 通过无障碍标签提取。
%hook UIView

- (void)didMoveToSuperview {
    %orig;
    const char *n = object_getClassName(self);
    if (n && (strstr(n, "CGDrawingView") || (strstr(n, "SwiftUI") && strstr(n, "Drawing")))) {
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
    }
}
