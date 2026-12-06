#import "FTEngine.h"
#import "FTConfig.h"
#import "FTPanelView.h"
#import <AudioToolbox/AudioToolbox.h>
#import <QuartzCore/QuartzCore.h>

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

+ (void)attachLongPressToView:(UIView *)view {
    if (![view isKindOfClass:[UILabel class]]) return;
    if (![FTConfig copyEnabled]) return;
    if ([self isInPanel:view]) return;
    if ([self isInControl:view]) return; // 不碰按钮的 titleLabel，避免吞掉点击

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
    NSString *text = nil;
    if ([view isKindOfClass:[UILabel class]]) {
        text = ((UILabel *)view).text;
    } else if ([view isKindOfClass:[UIButton class]]) {
        text = ((UIButton *)view).titleLabel.text;
    } else if ([view isKindOfClass:[UITextView class]]) {
        text = ((UITextView *)view).text;
    } else if ([view isKindOfClass:[UITextField class]]) {
        text = ((UITextField *)view).text;
    }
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
