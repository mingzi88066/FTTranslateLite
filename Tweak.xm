#import <UIKit/UIKit.h>
#import <objc/runtime.h>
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

%hook UILabel

- (void)didMoveToSuperview {
    %orig;
    [FTEngine attachLongPressToView:self];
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

        [[NSNotificationCenter defaultCenter] addObserverForName:UIPasteboardChangedNotification
                                                          object:nil
                                                           queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            [FTEngine handlePasteboardChange];
        }];
    }
}
