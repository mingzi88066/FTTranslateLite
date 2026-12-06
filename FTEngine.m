#import "FTEngine.h"
#import "FTConfig.h"
#import "FTPanelView.h"
#import <AudioToolbox/AudioToolbox.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>

static __weak FTPanelView *gPanel = nil;
static NSString *gLastShownText = nil;
static NSInteger gLastChangeCount = -1;
static NSTimeInterval gSuppressUntil = 0;

@implementation FTEngine

+ (BOOL)isInPanel:(UIView *)view {
    UIView *v = view;
    while (v) {
        if ([v isKindOfClass:[FTPanelView class]]) return YES;
        v = v.superview;
    }
    return NO;
}

+ (BOOL)isInCell:(UIView *)view {
    UIView *v = view.superview;
    while (v) {
        if ([v isKindOfClass:[UITableViewCell class]] ||
            [v isKindOfClass:[UICollectionViewCell class]] ||
            [v isKindOfClass:[UITableView class]] ||
            [v isKindOfClass:[UICollectionView class]]) {
            return YES;
        }
        v = v.superview;
    }
    return NO;
}

+ (BOOL)isInControl:(UIView *)view {
    UIView *v = view.superview;
    while (v) {
        if ([v isKindOfClass:[UIControl class]]) return YES;
        v = v.superview;
    }
    return NO;
}

// 是否是需要长按翻译的"文本类视图"。
// 普通 App 用 UILabel；SwiftUI 用 DisplayList.CGDrawingView 直接绘制文本（无 text 属性），
// 需要单独识别。UITextView/UITextField 交给系统编辑菜单，不在这里挂。
+ (BOOL)isTextLikeView:(UIView *)view {
    if (!view) return NO;
    if ([view isKindOfClass:[UILabel class]]) return YES;
    if ([view isKindOfClass:[UITextView class]] ||
        [view isKindOfClass:[UITextField class]]) return NO;

    const char *n = object_getClassName(view);
    if (!n) return NO;
    // 例：_TtCO7SwiftUI11DisplayList11ViewUpdater8Platform13CGDrawingView
    if (strstr(n, "CGDrawingView")) return YES;
    if (strstr(n, "SwiftUI") && strstr(n, "Drawing")) return YES;
    return NO;
}

// 从视图提取可翻译文本。SwiftUI 文本没有 text，优先取无障碍标签；
// 单个绘制视图拿不到时，向上找所在 cell/hosting 视图的整行无障碍文本。
+ (NSString *)textForView:(UIView *)view depth:(NSInteger)depth {
    if (!view || depth > 3) return nil;

    if ([view isKindOfClass:[UILabel class]]) {
        NSString *t = ((UILabel *)view).text;
        if (t.length) return t;
    } else if ([view isKindOfClass:[UIButton class]]) {
        NSString *t = ((UIButton *)view).titleLabel.text;
        if (t.length) return t;
    } else if ([view isKindOfClass:[UITextView class]]) {
        NSString *t = ((UITextView *)view).text;
        if (t.length) return t;
    } else if ([view isKindOfClass:[UITextField class]]) {
        NSString *t = ((UITextField *)view).text;
        if (t.length) return t;
    }

    // SwiftUI 等：先取自身无障碍文本
    NSString *a = nil;
    @try { a = view.accessibilityLabel; } @catch (NSException *e) {}
    if (a.length) return a;
    @try { a = view.accessibilityValue; } @catch (NSException *e) {}
    if (a.length) return a;

    // 向上找 cell / hosting / row 的整行无障碍文本
    UIView *v = view.superview;
    NSInteger d = 0;
    while (v && d < 10) {
        NSString *cls = NSStringFromClass([v class]);
        if ([cls containsString:@"Cell"] ||
            [cls containsString:@"Hosting"] ||
            [cls containsString:@"Row"]) {
            NSString *t = nil;
            @try { t = v.accessibilityLabel; } @catch (NSException *e) {}
            if (t.length) return t;
        }
        v = v.superview;
        d++;
    }

    // 兜底：子视图里找 UILabel 文本
    for (UIView *sub in view.subviews) {
        NSString *t = [self textForView:sub depth:depth + 1];
        if (t.length) return t;
    }
    return nil;
}

+ (NSString *)textForView:(UIView *)view {
    return [self textForView:view depth:0];
}

+ (void)attachLongPressToView:(UIView *)view {
    if (![self isTextLikeView:view]) return;
    if (![FTConfig copyEnabled]) return;
    if ([self isInPanel:view]) return;
    // 只对 UILabel 排除按钮内的 titleLabel；SwiftUI 绘制视图不受此限
    if ([view isKindOfClass:[UILabel class]] && [self isInControl:view]) return;

    NSString *bundleId = [NSBundle mainBundle].bundleIdentifier ?: @"";
    if (![FTConfig isBundleAllowed:bundleId]) return;

    UILabel *label = (UILabel *)view;

    for (UIGestureRecognizer *g in label.gestureRecognizers) {
        if ([g isKindOfClass:[UILongPressGestureRecognizer class]] &&
            [g.name isEqualToString:@"ft.longpress"]) {
            return;
        }
    }

    if (!label.userInteractionEnabled) {
        label.userInteractionEnabled = YES;
    }

    UILongPressGestureRecognizer *press =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    press.minimumPressDuration = 0.45;
    press.allowableMovement = 12;
    press.name = @"ft.longpress";
    [label addGestureRecognizer:press];
}

+ (void)handleLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;

    UIView *view = g.view;
    NSString *text = [self textForView:view];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length || text.length > 4000) return;
    if ([text isEqualToString:@"按住 说话"] || [text isEqualToString:@"提出问题"]) return;

    [self setPasteboardSuppressed:YES];
    [UIPasteboard generalPasteboard].string = text;
    AudioServicesPlaySystemSound(1104);

    UILabel *sourceLabel = [view isKindOfClass:[UILabel class]] ? (UILabel *)view : nil;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self setPasteboardSuppressed:NO];
        [self showPanelForText:text sourceLabel:sourceLabel];
    });
}

+ (void)setPasteboardSuppressed:(BOOL)suppressed {
    gSuppressUntil = suppressed ? (CACurrentMediaTime() + 1.2) : 0;
}

+ (void)showPanelForText:(NSString *)text {
    [self showPanelForText:text sourceLabel:nil];
}

+ (void)showPanelForText:(NSString *)text sourceLabel:(UILabel *)label {
    NSString *t = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!t.length) return;
    if (![FTConfig copyEnabled]) return;
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;

    NSString *bundleId = [NSBundle mainBundle].bundleIdentifier ?: @"";
    if (![FTConfig isBundleAllowed:bundleId]) return;

    if (gPanel && gLastShownText && [gLastShownText isEqualToString:t] && gPanel.superview) {
        return;
    }
    [gPanel dismiss];
    gPanel = nil;

    gLastShownText = [t copy];
    FTPanelView *panel = [[FTPanelView alloc] initWithText:t];
    panel.sourceLabel = label;
    gPanel = panel;
    [panel show];
}

+ (void)handlePasteboardChange {
    if (![FTConfig popupEnabled]) return;
    if (CACurrentMediaTime() < gSuppressUntil) return;

    NSString *bundleId = [NSBundle mainBundle].bundleIdentifier ?: @"";
    if (![FTConfig isBundleAllowed:bundleId]) return;

    UIPasteboard *pb = [UIPasteboard generalPasteboard];
    if (pb.changeCount == gLastChangeCount) return;
    gLastChangeCount = pb.changeCount;

    NSString *text = pb.string;
    if (!text.length || text.length > 4000) return;
    if (gLastShownText && [gLastShownText isEqualToString:text]) return;

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self showPanelForText:text];
    });
}

+ (NSString *)selectedTextOfResponder:(UIResponder *)responder {
    if ([responder isKindOfClass:[UITextView class]]) {
        UITextView *tv = (UITextView *)responder;
        NSRange r = tv.selectedRange;
        if (r.length && r.location + r.length <= tv.text.length) {
            return [tv.text substringWithRange:r];
        }
    } else if ([responder isKindOfClass:[UITextField class]]) {
        UITextField *tf = (UITextField *)responder;
        UITextRange *range = tf.selectedTextRange;
        if (range && !range.isEmpty) {
            return [tf textInRange:range];
        }
    }
    return nil;
}

@end
