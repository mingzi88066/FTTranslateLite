// 注入入口（普通 Objective-C + MSHookMessageEx，不再依赖 Logos 预处理）
//
// 原来这里是 Tweak.xm（%hook / %orig）。本机没有 Theos/Logos，逻辑逐一对照
// 原文件搬运，行为保持一致，另外：
//   · 每个入口都先过 FTConfig processAllowed（应用开关关掉的 App 不生效）；
//   · 关掉的 App 里不挂长按手势、不往编辑菜单塞「翻译」项；
//   · 桌面（SpringBoard）不是 App，不弹框。
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <substrate.h>
#include <string.h>
#include <unistd.h>
#import "FTEngine.h"
#import "FTConfig.h"

#ifndef APELIN_PACKAGE_ID
#define APELIN_PACKAGE_ID "com.ft.navtranslate.pro"
#endif
#ifndef APELIN_BUILD_ID
#define APELIN_BUILD_ID "dev"
#endif

static os_log_t FTLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create(APELIN_PACKAGE_ID, "tweak");
    });
    return log;
}

static BOOL FTActive(void) {
    return [FTConfig processAllowed];
}

#pragma mark - 「翻译」菜单项

static BOOL FTIsTranslateItem(id item) {
    return [item isKindOfClass:[UIMenuItem class]] &&
           ((UIMenuItem *)item).action == @selector(ftTranslateSelection:);
}

static void FTTranslateSelectionIMP(id self, SEL _cmd, id sender) {
    if (!FTActive()) return;
    NSString *text = [FTEngine selectedTextOfResponder:(UIResponder *)self];
    if (text.length) {
        [FTEngine showPanelForText:text];
    }
}

static void FTInstallMenuItems(void) {
    if (!FTActive()) return;
    UIMenuController *mc = [UIMenuController sharedMenuController];
    NSArray *items = mc.menuItems ?: @[];
    for (UIMenuItem *i in items) {
        if (FTIsTranslateItem(i)) return;
    }
    mc.menuItems = [items arrayByAddingObject:
                    [[UIMenuItem alloc] initWithTitle:@"翻译"
                                               action:@selector(ftTranslateSelection:)]];
}

#pragma mark - UILabel

static void (*FTOrigLabelDidMoveToSuperview)(id, SEL);
static void FTHookedLabelDidMoveToSuperview(id self, SEL _cmd) {
    if (FTOrigLabelDidMoveToSuperview) FTOrigLabelDidMoveToSuperview(self, _cmd);
    if (!FTActive()) return;
    [FTEngine attachLongPressToView:(UIView *)self];
}

// 替换功能：label 被设置为原文时，自动显示已保存的译文。
static void (*FTOrigLabelSetText)(id, SEL, NSString *);
static void FTHookedLabelSetText(id self, SEL _cmd, NSString *text) {
    NSString *final = text;
    if (final.length && FTActive() && ![FTEngine isInPanel:(UIView *)self]) {
        NSString *repl = [FTConfig replacementForText:final];
        if (repl.length) final = repl;
    }
    if (FTOrigLabelSetText) FTOrigLabelSetText(self, _cmd, final);
}

// 富文本标签同样套用替换映射（属性保持不变，只换文字）
static void (*FTOrigLabelSetAttributedText)(id, SEL, NSAttributedString *);
static void FTHookedLabelSetAttributedText(id self, SEL _cmd, NSAttributedString *text) {
    NSAttributedString *final = text;
    NSString *plain = text.string;
    if (plain.length && FTActive() && ![FTEngine isInPanel:(UIView *)self]) {
        NSString *repl = [FTConfig replacementForText:plain];
        if (repl.length && ![repl isEqualToString:plain]) {
            NSMutableAttributedString *m = [text mutableCopy];
            [m replaceCharactersInRange:NSMakeRange(0, m.length) withString:repl];
            final = m;
        }
    }
    if (FTOrigLabelSetAttributedText) FTOrigLabelSetAttributedText(self, _cmd, final);
}

#pragma mark - UIWindow / UIView

// SwiftUI 的文本由 DisplayList.CGDrawingView 直接绘制，不是 UILabel，
// 而且它的父类自己实现了 didMoveToSuperview，hook UIView 根本拦不到。
// 因此改为窗口级旁听长按手势：命中点用 hitTest 定位，再用几何+无障碍提取文字。
static void (*FTOrigWindowMakeKeyAndVisible)(id, SEL);
static void FTHookedWindowMakeKeyAndVisible(id self, SEL _cmd) {
    if (FTOrigWindowMakeKeyAndVisible) FTOrigWindowMakeKeyAndVisible(self, _cmd);
    if (!FTActive()) return;
    [FTEngine attachWindowLongPress:(UIWindow *)self];
}

// 双保险：SwiftUI 的绘制视图用 didMoveToWindow 挂精准手势。
static void (*FTOrigViewDidMoveToWindow)(id, SEL);
static void FTHookedViewDidMoveToWindow(id self, SEL _cmd) {
    if (FTOrigViewDidMoveToWindow) FTOrigViewDidMoveToWindow(self, _cmd);
    if (!FTActive()) return;
    UIView *view = (UIView *)self;
    if (!view.window) return;
    const char *n = object_getClassName(view);
    if (n && strstr(n, "CGDrawingView")) {
        [FTEngine attachLongPressToView:view];
    }
}

#pragma mark - UIMenuController

static void (*FTOrigSetMenuItems)(id, SEL, NSArray *);
static void FTHookedSetMenuItems(id self, SEL _cmd, NSArray *menuItems) {
    NSArray *final = menuItems;
    if (FTActive()) {
        NSMutableArray *items = [menuItems mutableCopy] ?: [NSMutableArray array];
        BOOL exists = NO;
        for (UIMenuItem *i in items) {
            if (FTIsTranslateItem(i)) { exists = YES; break; }
        }
        if (!exists) {
            [items addObject:[[UIMenuItem alloc] initWithTitle:@"翻译"
                                                        action:@selector(ftTranslateSelection:)]];
        }
        final = items;
    }
    if (FTOrigSetMenuItems) FTOrigSetMenuItems(self, _cmd, final);
}

#pragma mark - UITextView / UITextField

// 两个类共用同一套实现：菜单里塞「翻译」，点它就对选中文字弹翻译框。
static void FTAppendTranslateMenu(id self, id builder) {
    if (!FTActive()) return;
    if (![builder respondsToSelector:@selector(insertSiblingMenu:beforeMenuForIdentifier:)]) return;
    if ([FTEngine selectedTextOfResponder:(UIResponder *)self].length == 0) return;

    @try {
        __weak UIView *weakSelf = (UIView *)self;
        UIAction *action = [UIAction actionWithTitle:@"翻译"
                                               image:[UIImage systemImageNamed:@"character.book.closed"]
                                          identifier:@"ft.translate.action"
                                             handler:^(UIAction *a) {
            __strong UIView *strongSelf = weakSelf;
            if (!strongSelf) return;
            NSString *text = [FTEngine selectedTextOfResponder:(UIResponder *)strongSelf];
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

static BOOL (*FTOrigTextViewCanPerformAction)(id, SEL, SEL, id);
static BOOL FTHookedTextViewCanPerformAction(id self, SEL _cmd, SEL action, id sender) {
    if (action == @selector(ftTranslateSelection:)) {
        if (!FTActive()) return NO;
        return [FTEngine selectedTextOfResponder:(UIResponder *)self].length > 0;
    }
    return FTOrigTextViewCanPerformAction ? FTOrigTextViewCanPerformAction(self, _cmd, action, sender) : NO;
}

static void (*FTOrigTextViewBuildMenu)(id, SEL, id);
static void FTHookedTextViewBuildMenu(id self, SEL _cmd, id builder) {
    if (FTOrigTextViewBuildMenu) FTOrigTextViewBuildMenu(self, _cmd, builder);
    FTAppendTranslateMenu(self, builder);
}

static BOOL (*FTOrigTextFieldCanPerformAction)(id, SEL, SEL, id);
static BOOL FTHookedTextFieldCanPerformAction(id self, SEL _cmd, SEL action, id sender) {
    if (action == @selector(ftTranslateSelection:)) {
        if (!FTActive()) return NO;
        return [FTEngine selectedTextOfResponder:(UIResponder *)self].length > 0;
    }
    return FTOrigTextFieldCanPerformAction ? FTOrigTextFieldCanPerformAction(self, _cmd, action, sender) : NO;
}

static void (*FTOrigTextFieldBuildMenu)(id, SEL, id);
static void FTHookedTextFieldBuildMenu(id self, SEL _cmd, id builder) {
    if (FTOrigTextFieldBuildMenu) FTOrigTextFieldBuildMenu(self, _cmd, builder);
    FTAppendTranslateMenu(self, builder);
}

#pragma mark - 设置变化

static void FTSettingsChanged(CFNotificationCenterRef center, void *observer,
                              CFStringRef name, const void *object,
                              CFDictionaryRef userInfo) {
    [FTConfig invalidateCache];
    dispatch_async(dispatch_get_main_queue(), ^{
        if (FTActive()) {
            [FTEngine installWindowLongPress];
        } else {
            [FTEngine dismissPanel];
        }
    });
}

#pragma mark - 诊断

// 一行诊断日志：本进程解析到的设置文件、能否读到 App 开关与百度 id/key。
static void FTLogDiagnostics(void) {
    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"";
    NSString *path = [FTConfig prefsFilePath];
    NSDictionary *fileDict = path ? [NSDictionary dictionaryWithContentsOfFile:path] : nil;
    NSUInteger dictCount = [fileDict isKindOfClass:[NSDictionary class]] ? fileDict.count : 0;
    os_log(FTLog(), "FTProbe %{public}s path=%{public}s dict=%lu states=%lu id=%d key=%d allowed=%d",
           bid.UTF8String,
           path.UTF8String ?: "-",
           (unsigned long)dictCount,
           (unsigned long)[FTConfig appStates].count,
           [FTConfig baiduAppId].length > 0,
           [FTConfig baiduKey].length > 0,
           FTActive());
}

#pragma mark - 安装

__attribute__((constructor)) static void FTTweakInitialize(void) {
    @autoreleasepool {
        // 确认加载用的一行：apelin_package_confirm_loaded 认这行和这个 build id
        os_log(FTLog(), "ApelinLoaded %{public}s in %{public}s", APELIN_BUILD_ID, getprogname());
        FTLogDiagnostics();

        // 目标进程判断：只有被勾选生效的 App 才安装钩子/监听器；
        // 其余 App（开关关闭、桌面等）只留下加载标记，不做任何事、不弹框。
        if (!FTActive()) return;

        // 进程启动时先记录剪贴板基线，避免启动时把旧剪贴板内容当成复制而弹框
        [FTEngine primePasteboard];

        Class uiLabel = objc_getClass("UILabel");
        Class uiWindow = objc_getClass("UIWindow");
        Class uiView = objc_getClass("UIView");
        Class menuController = objc_getClass("UIMenuController");
        Class textView = objc_getClass("UITextView");
        Class textField = objc_getClass("UITextField");

        if (uiLabel) {
            MSHookMessageEx(uiLabel, @selector(didMoveToSuperview),
                            (IMP)FTHookedLabelDidMoveToSuperview,
                            (IMP *)&FTOrigLabelDidMoveToSuperview);
            MSHookMessageEx(uiLabel, @selector(setText:),
                            (IMP)FTHookedLabelSetText,
                            (IMP *)&FTOrigLabelSetText);
            MSHookMessageEx(uiLabel, @selector(setAttributedText:),
                            (IMP)FTHookedLabelSetAttributedText,
                            (IMP *)&FTOrigLabelSetAttributedText);
        }
        if (uiWindow) {
            MSHookMessageEx(uiWindow, @selector(makeKeyAndVisible),
                            (IMP)FTHookedWindowMakeKeyAndVisible,
                            (IMP *)&FTOrigWindowMakeKeyAndVisible);
        }
        if (uiView) {
            MSHookMessageEx(uiView, @selector(didMoveToWindow),
                            (IMP)FTHookedViewDidMoveToWindow,
                            (IMP *)&FTOrigViewDidMoveToWindow);
        }
        if (menuController) {
            MSHookMessageEx(menuController, @selector(setMenuItems:),
                            (IMP)FTHookedSetMenuItems,
                            (IMP *)&FTOrigSetMenuItems);
        }
        if (textView) {
            class_addMethod(textView, @selector(ftTranslateSelection:),
                            (IMP)FTTranslateSelectionIMP, "v@:@");
            MSHookMessageEx(textView, @selector(canPerformAction:withSender:),
                            (IMP)FTHookedTextViewCanPerformAction,
                            (IMP *)&FTOrigTextViewCanPerformAction);
            MSHookMessageEx(textView, @selector(buildMenuWithBuilder:),
                            (IMP)FTHookedTextViewBuildMenu,
                            (IMP *)&FTOrigTextViewBuildMenu);
        }
        if (textField) {
            class_addMethod(textField, @selector(ftTranslateSelection:),
                            (IMP)FTTranslateSelectionIMP, "v@:@");
            MSHookMessageEx(textField, @selector(canPerformAction:withSender:),
                            (IMP)FTHookedTextFieldCanPerformAction,
                            (IMP *)&FTOrigTextFieldCanPerformAction);
            MSHookMessageEx(textField, @selector(buildMenuWithBuilder:),
                            (IMP)FTHookedTextFieldBuildMenu,
                            (IMP *)&FTOrigTextFieldBuildMenu);
        }

        FTInstallMenuItems();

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
            [FTEngine primePasteboard];
            [FTEngine installWindowLongPress];
        }];
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification
                                                         object:nil
                                                          queue:[NSOperationQueue mainQueue]
                                                     usingBlock:^(NSNotification *note) {
            [FTEngine markActive];
            [FTEngine installWindowLongPress];
        }];
        [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                         object:nil
                                                          queue:[NSOperationQueue mainQueue]
                                                     usingBlock:^(NSNotification *note) {
            [FTEngine primePasteboard];
        }];

        // 设置变化后立刻按新开关生效（开启时补挂手势，关闭时后续调用直接返回）
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL,
                                        FTSettingsChanged,
                                        CFSTR("cn.ft.navtranslate.changed"),
                                        NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [FTEngine installWindowLongPress];
        });
    }
}
