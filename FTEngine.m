#import "FTEngine.h"
#import "FTConfig.h"
#import "FTPanelView.h"
#import <AudioToolbox/AudioToolbox.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#include <string.h>

static __weak FTPanelView *gPanel = nil;
static NSString *gLastShownText = nil;
static NSInteger gLastChangeCount = -1;
static BOOL gPasteboardPrimed = NO;
static NSTimeInterval gSuppressUntil = 0;
static NSTimeInterval gLastFireTime = 0;
static NSTimeInterval gActiveSince = 0;

// SwiftUI 常把可访问文本放在 accessibilityElements 里（这些不是 UIView 子视图，
// 只走 subviews 会全部漏掉），这里单独声明最小协议来读取。
@protocol FTAccContainer <NSObject>
- (NSInteger)accessibilityElementCount;
- (id)accessibilityElementAtIndex:(NSInteger)index;
@end

@interface FTEngine ()
+ (void)collectAccessibilityTextAtPoint:(CGPoint)screenPoint
                                    from:(id)element
                                   depth:(NSInteger)depth
                                   label:(NSString **)outLabel
                                    area:(CGFloat *)outArea;
+ (void)walkAccessibilityAtPoint:(CGPoint)screenPoint
                          inView:(UIView *)view
                           depth:(NSInteger)depth
                           label:(NSString **)outLabel
                            area:(CGFloat *)outArea;
+ (NSString *)accessibilityTextAtPoint:(CGPoint)point inWindow:(UIWindow *)window;
+ (UILabel *)labelWithText:(NSString *)text inView:(UIView *)root depth:(NSInteger)depth;
@end

@implementation FTEngine

#pragma mark - 基础判断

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

// 输入框交给系统自带编辑菜单（已有「翻译」项），窗口长按不抢
+ (BOOL)isInTextEditor:(UIView *)view {
    UIView *v = view;
    NSInteger d = 0;
    while (v && d < 12) {
        if ([v isKindOfClass:[UITextView class]] ||
            [v isKindOfClass:[UITextField class]]) return YES;
        v = v.superview;
        d++;
    }
    return NO;
}

// 是否是需要长按翻译的"文本类视图"（仅用于 UILabel 那条精准挂载路径）
+ (BOOL)isTextLikeView:(UIView *)view {
    if (!view) return NO;
    if ([view isKindOfClass:[UILabel class]]) return YES;
    if ([view isKindOfClass:[UITextView class]] ||
        [view isKindOfClass:[UITextField class]]) return NO;

    const char *n = object_getClassName(view);
    if (!n) return NO;
    if (strstr(n, "CGDrawingView")) return YES;
    if (strstr(n, "SwiftUI") && strstr(n, "Drawing")) return YES;
    return NO;
}

#pragma mark - 文字提取

// 视图自身直接携带的文本（不做任何递归）
+ (NSString *)directTextOfView:(UIView *)v {
    if ([v isKindOfClass:[UILabel class]]) return ((UILabel *)v).text;
    if ([v isKindOfClass:[UITextView class]]) return ((UITextView *)v).text;
    if ([v isKindOfClass:[UITextField class]]) return ((UITextField *)v).text;
    if ([v isKindOfClass:[UIButton class]]) return ((UIButton *)v).titleLabel.text;
    return nil;
}

// 视图的无障碍文本（SwiftUI 的文本通常在这里）
+ (NSString *)accessibilityTextOfView:(UIView *)v {
    if (!v) return nil;
    NSString *t = nil;
    @try { t = v.accessibilityLabel; } @catch (NSException *e) {}
    if (t.length) return t;
    @try { t = v.accessibilityValue; } @catch (NSException *e) {}
    if (t.length) return t;
    @try { t = v.accessibilityHint; } @catch (NSException *e) {}
    if (t.length) return t;
    return nil;
}

// 读取容器的无障碍元素文本（UIAccessibilityContainer 协议）。
// UIView 默认实现可能抛异常，全部 @try 兜住。
+ (NSArray *)accessibilityTextsOfContainer:(UIView *)container {
    NSMutableArray *out = [NSMutableArray array];
    if (!container) return out;
    @try {
        if (![container respondsToSelector:@selector(accessibilityElementCount)] ||
            ![container respondsToSelector:@selector(accessibilityElementAtIndex:)]) {
            return out;
        }
        id<FTAccContainer> c = (id<FTAccContainer>)container;
        NSInteger n = [c accessibilityElementCount];
        if (n <= 0 || n > 300) return out;
        for (NSInteger i = 0; i < n; i++) {
            id el = nil;
            @try { el = [c accessibilityElementAtIndex:i]; } @catch (NSException *e) { el = nil; }
            if (!el) continue;
            NSString *t = nil;
            @try {
                if ([el respondsToSelector:@selector(accessibilityLabel)]) {
                    t = [el accessibilityLabel];
                }
            } @catch (NSException *e) { t = nil; }
            if (!t.length) {
                @try {
                    if ([el respondsToSelector:@selector(accessibilityValue)]) {
                        t = [el accessibilityValue];
                    }
                } @catch (NSException *e) { t = nil; }
            }
            if (t.length && t.length <= 500) [out addObject:t];
        }
    } @catch (NSException *e) {
    }
    return out;
}

// 在 root 的子树里找"几何上包含 point"的文本视图（point 用 root 坐标系）。
// 逆序遍历：后 add 的视图在上层，优先命中，避免取到底层背景文本。
+ (NSString *)textInSubtreeOf:(UIView *)root atPoint:(CGPoint)p depth:(NSInteger)depth {
    if (!root || depth > 12) return nil;
    NSArray *subs = root.subviews;
    for (NSInteger i = (NSInteger)subs.count - 1; i >= 0; i--) {
        UIView *sub = subs[(NSUInteger)i];
        if (![sub isKindOfClass:[UIView class]]) continue;
        if (sub.hidden || sub.alpha < 0.01) continue;

        CGRect f = sub.frame; // 相对 root
        BOOL contains = CGRectContainsPoint(f, p);

        if (contains) {
            NSString *t = [self directTextOfView:sub];
            if (t.length) return t;
            t = [self accessibilityTextOfView:sub];
            if (t.length) return t;
        }

        // 继续下钻（把坐标换算到 sub 自己的坐标系）
        CGPoint lp = CGPointMake(p.x - f.origin.x, p.y - f.origin.y);
        if (CGRectContainsPoint(sub.bounds, lp)) {
            NSString *t2 = [self textInSubtreeOf:sub atPoint:lp depth:depth + 1];
            if (t2.length) return t2;
        }
    }
    return nil;
}

// 收集整棵子树里的文本，按屏幕纵坐标排序拼接（多行文本合成一段）
+ (void)collectText:(UIView *)v into:(NSMutableArray *)out depth:(NSInteger)depth {
    if (!v || depth > 12 || out.count >= 80) return;
    if (v.hidden || v.alpha < 0.01) return;

    NSString *t = [self directTextOfView:v];
    if (!t.length) t = [self accessibilityTextOfView:v];
    if (t.length && t.length <= 500) {
        CGRect r = v.frame;
        [out addObject:@{@"y": @(r.origin.y), @"t": t}];
    }
    for (UIView *s in v.subviews) {
        [self collectText:s into:out depth:depth + 1];
    }
}

+ (NSString *)collectTextInTree:(UIView *)root {
    if (!root) return nil;

    // 优先用容器自己的无障碍元素：SwiftUI 的文本常常只在这里，不在 subviews
    NSArray *acc = [self accessibilityTextsOfContainer:root];
    if (acc.count) {
        NSMutableArray *uniq = [NSMutableArray array];
        for (NSString *t in acc) {
            if (t.length && ![uniq containsObject:t]) [uniq addObject:t];
        }
        if (uniq.count) return [uniq componentsJoinedByString:@" "];
    }

    NSMutableArray *items = [NSMutableArray array];
    [self collectText:root into:items depth:0];
    if (!items.count) return nil;

    [items sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"y"] compare:b[@"y"]];
    }];

    NSMutableArray *texts = [NSMutableArray array];
    for (NSDictionary *d in items) {
        NSString *t = d[@"t"];
        if (!t.length) continue;
        if (![texts containsObject:t]) [texts addObject:t];
    }
    if (!texts.count) return nil;
    return [texts componentsJoinedByString:@" "];
}

// 兼容旧调用：无坐标场景（精准挂载路径），自身取不到就向上找容器
+ (NSString *)textForView:(UIView *)view {
    if (!view) return nil;

    NSString *t = [self directTextOfView:view];
    if (t.length) return t;
    t = [self accessibilityTextOfView:view];
    if (t.length) return t;

    UIView *v = view.superview;
    NSInteger d = 0;
    while (v && d < 14) {
        t = [self accessibilityTextOfView:v];
        if (t.length) return t;

        NSString *cls = NSStringFromClass([v class]);
        BOOL isContainer = [v isKindOfClass:[UITableViewCell class]] ||
                           [v isKindOfClass:[UICollectionViewCell class]] ||
                           [cls containsString:@"Cell"] ||
                           [cls containsString:@"Hosting"] ||
                           [cls containsString:@"Row"];
        if (isContainer) {
            t = [self collectTextInTree:v];
            if (t.length) return t;
            break;
        }
        v = v.superview;
        d++;
    }
    return [self collectTextInTree:view];
}

// 给定窗口内坐标与命中视图，尽力取出"这一处"的文字
+ (NSString *)textAtPoint:(CGPoint)point inWindow:(UIWindow *)window hitView:(UIView *)hit {
    if (!hit) return nil;

    // 0) 无障碍树里最贴近该点的元素（SwiftUI / 自绘文本只有这条能取到）
    NSString *accText = [self accessibilityTextAtPoint:point inWindow:window];
    if (accText.length) return accText;

    // 1) 命中的视图本身
    NSString *t = [self directTextOfView:hit];
    if (t.length) return t;
    t = [self accessibilityTextOfView:hit];
    if (t.length) return t;

    // 2) 逐层向上：先看自己的无障碍，再在自己的子树里按坐标找
    UIView *v = hit.superview;
    NSInteger d = 0;
    while (v && d < 14) {
        if ([v isKindOfClass:[FTPanelView class]]) return nil;

        t = [self accessibilityTextOfView:v];
        if (t.length) return t;

        CGPoint lp = [v convertPoint:point fromView:window];
        if (CGRectContainsPoint(v.bounds, lp)) {
            t = [self textInSubtreeOf:v atPoint:lp depth:0];
            if (t.length) return t;
        }

        // 到 Cell / Hosting 层就收：再往上会把整页文本串起来
        NSString *cls = NSStringFromClass([v class]);
        BOOL isContainer = [v isKindOfClass:[UITableViewCell class]] ||
                           [v isKindOfClass:[UICollectionViewCell class]] ||
                           [cls containsString:@"Cell"] ||
                           [cls containsString:@"Hosting"] ||
                           [cls containsString:@"Row"];
        if (isContainer) {
            t = [self collectTextInTree:v];
            if (t.length) return t;
            break;
        }
        v = v.superview;
        d++;
    }

    // 3) 最后兜底：hit 的父视图子树
    UIView *pv = hit.superview;
    if (pv) {
        CGPoint lp = [pv convertPoint:point fromView:window];
        t = [self textInSubtreeOf:pv atPoint:lp depth:0];
        if (t.length) return t;
    }
    return nil;
}

// SwiftUI / 自绘文本：按屏幕坐标在无障碍树里找元素（SwiftUI 会把文字作为
// 无障碍元素挂在容器上，带 label 和屏幕坐标 frame），取面积最小的那个，
// 也就是最贴近点击位置的那条文字。
+ (void)collectAccessibilityTextAtPoint:(CGPoint)screenPoint
                                    from:(id)element
                                   depth:(NSInteger)depth
                                   label:(NSString **)outLabel
                                    area:(CGFloat *)outArea {
    if (!element || depth > 32) return;
    @try {
        if ([element respondsToSelector:@selector(isAccessibilityElement)] &&
            [element isAccessibilityElement] &&
            [element respondsToSelector:@selector(accessibilityFrame)]) {
            CGRect frame = [element accessibilityFrame];
            if (!CGRectIsEmpty(frame) && CGRectContainsPoint(frame, screenPoint)) {
                NSString *t = nil;
                if ([element respondsToSelector:@selector(accessibilityLabel)]) {
                    t = [element accessibilityLabel];
                }
                if (!t.length && [element respondsToSelector:@selector(accessibilityValue)]) {
                    t = [element accessibilityValue];
                }
                if (t.length && t.length <= 500) {
                    CGFloat area = frame.size.width * frame.size.height;
                    if (*outArea < 0 || area < *outArea) {
                        *outArea = area;
                        *outLabel = t;
                    }
                }
            }
        }
        if ([element respondsToSelector:@selector(accessibilityElementCount)]) {
            NSInteger n = [element accessibilityElementCount];
            if (n > 0 && n < 400) {
                for (NSInteger i = 0; i < n; i++) {
                    id child = nil;
                    @try { child = [element accessibilityElementAtIndex:i]; }
                    @catch (NSException *e) { child = nil; }
                    if (child) {
                        [self collectAccessibilityTextAtPoint:screenPoint
                                                         from:child
                                                        depth:depth + 1
                                                        label:outLabel
                                                         area:outArea];
                    }
                }
            }
        }
    } @catch (NSException *e) {
    }
}

+ (void)walkAccessibilityAtPoint:(CGPoint)screenPoint
                          inView:(UIView *)view
                           depth:(NSInteger)depth
                           label:(NSString **)outLabel
                            area:(CGFloat *)outArea {
    if (!view || depth > 24) return;
    [self collectAccessibilityTextAtPoint:screenPoint from:view depth:0 label:outLabel area:outArea];
    for (UIView *sub in view.subviews) {
        [self walkAccessibilityAtPoint:screenPoint inView:sub depth:depth + 1 label:outLabel area:outArea];
    }
}

+ (NSString *)accessibilityTextAtPoint:(CGPoint)point inWindow:(UIWindow *)window {
    if (!window) return nil;
    CGPoint screenPoint = [window convertPoint:point toView:nil];
    NSString *label = nil;
    CGFloat area = -1;
    [self walkAccessibilityAtPoint:screenPoint inView:window depth:0 label:&label area:&area];
    return label;
}

// 在子树里找显示着这段文字的那个 UILabel。
// hitTest 命中的通常是 cell / 容器（UILabel 默认 userInteractionEnabled = NO），
// 所以“替换”要靠这里找回真正的 label。
+ (UILabel *)labelWithText:(NSString *)text inView:(UIView *)root depth:(NSInteger)depth {
    if (!root || !text.length || depth > 12) return nil;
    if ([root isKindOfClass:[UILabel class]] && [((UILabel *)root).text isEqualToString:text]) {
        return (UILabel *)root;
    }
    for (UIView *sub in root.subviews) {
        UILabel *found = [self labelWithText:text inView:sub depth:depth + 1];
        if (found) return found;
    }
    return nil;
}

+ (UILabel *)labelWithText:(NSString *)text inWindow:(UIWindow *)window {
    if (!window || !text.length) return nil;
    return [self labelWithText:text inView:window depth:0];
}

#pragma mark - UILabel 精准挂载（原有路径，保留）

+ (void)attachLongPressToView:(UIView *)view {
    if (![self isTextLikeView:view]) return;
    if (![FTConfig copyEnabled]) return;
    if ([self isInPanel:view]) return;
    // 只对 UILabel 排除按钮内的 titleLabel，避免吞掉按钮点击
    if ([view isKindOfClass:[UILabel class]] && [self isInControl:view]) return;

    if (![FTConfig processAllowed]) return;

    UIView *target = view;

    for (UIGestureRecognizer *g in target.gestureRecognizers) {
        if ([g isKindOfClass:[UILongPressGestureRecognizer class]] &&
            [g.name isEqualToString:@"ft.longpress"]) {
            return;
        }
    }

    if (!target.userInteractionEnabled) {
        target.userInteractionEnabled = YES;
    }

    UILongPressGestureRecognizer *press =
        [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleLongPress:)];
    press.minimumPressDuration = 0.45;
    press.allowableMovement = 12;
    press.name = @"ft.longpress";
    [target addGestureRecognizer:press];
}

+ (void)handleLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;
    if (![FTConfig processAllowed]) return;

    NSTimeInterval now = CACurrentMediaTime();
    if (now - gLastFireTime < 0.6) return;

    UIView *view = g.view;
    if ([self isInPanel:view]) return;

    NSString *text = [self textForView:view];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length || text.length > 4000) return;
    if ([text isEqualToString:@"按住 说话"] || [text isEqualToString:@"提出问题"]) return;

    gLastFireTime = now;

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

#pragma mark - 窗口级长按（覆盖 SwiftUI / 自绘文本）

// 手势 delegate 用真正的实例（类对象做 weak delegate 有歧义，部分系统版本不回调）
+ (instancetype)shared {
    static FTEngine *s = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[FTEngine alloc] init]; });
    return s;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES; // 旁听，不和 App 自己的手势抢
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    return YES;
}

+ (void)attachWindowLongPress:(UIWindow *)window {
    if (![window isKindOfClass:[UIWindow class]]) return;
    // 当前 App 没开生效时，连旁听手势都不挂
    if (![FTConfig processAllowed]) return;

    for (UIGestureRecognizer *g in window.gestureRecognizers) {
        if ([g.name isEqualToString:@"ft.window.longpress"]) return;
    }

    UILongPressGestureRecognizer *press =
        [[UILongPressGestureRecognizer alloc] initWithTarget:[FTEngine class]
                                                     action:@selector(handleWindowLongPress:)];
    press.minimumPressDuration = 0.4;
    press.allowableMovement = 20;
    press.cancelsTouchesInView = NO;  // 不影响 App 原有交互
    press.delaysTouchesBegan = NO;
    press.delaysTouchesEnded = NO;
    press.delegate = (id)[FTEngine shared];
    press.name = @"ft.window.longpress";
    [window addGestureRecognizer:press];
}

+ (void)installWindowLongPress {
    UIApplication *app = [UIApplication sharedApplication];
    for (UIWindow *w in app.windows) {
        [self attachWindowLongPress:w];
    }
}

+ (void)handleWindowLongPress:(UILongPressGestureRecognizer *)g {
    if (g.state != UIGestureRecognizerStateBegan) return;

    NSTimeInterval now = CACurrentMediaTime();
    if (now - gLastFireTime < 0.6) return;

    if (![FTConfig copyEnabled]) return;
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;

    if (![FTConfig processAllowed]) return;

    UIWindow *window = (UIWindow *)g.view;
    if (![window isKindOfClass:[UIWindow class]]) return;

    CGPoint p = [g locationInView:window];
    UIView *hit = [window hitTest:p withEvent:nil];

    if (hit && [self isInPanel:hit]) return;
    if (hit && [self isInTextEditor:hit]) return;

    NSString *text = nil;
    if (hit) {
        text = [self textAtPoint:p inWindow:window hitView:hit];
    }
    if (!text.length) {
        // hitTest 拿不到（视图不参与交互）时，直接在窗口树里按坐标找文字
        text = [self textInSubtreeOf:window atPoint:p depth:0];
    }
    if (!text.length) {
        text = [self accessibilityTextAtPoint:p inWindow:window];
    }

    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!text.length || text.length > 4000) return;
    if ([text isEqualToString:@"按住 说话"] || [text isEqualToString:@"提出问题"]) return;

    gLastFireTime = now;

    [self setPasteboardSuppressed:YES];
    [UIPasteboard generalPasteboard].string = text;
    AudioServicesPlaySystemSound(1104);

    UILabel *sourceLabel = [hit isKindOfClass:[UILabel class]] ? (UILabel *)hit : nil;
    if (!sourceLabel && hit) {
        // hitTest 通常命中的是 cell/容器，往回找真正显示这段文字的 label
        sourceLabel = [self labelWithText:text inView:hit depth:0];
    }
    if (!sourceLabel && window) {
        sourceLabel = [self labelWithText:text inView:window depth:0];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.12 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self setPasteboardSuppressed:NO];
        [self showPanelForText:text sourceLabel:sourceLabel];
    });
}

#pragma mark - 面板 / 剪贴板

+ (void)setPasteboardSuppressed:(BOOL)suppressed {
    gSuppressUntil = suppressed ? (CACurrentMediaTime() + 1.2) : 0;
}

// 记录当前剪贴板 changeCount 作为基线，不读取剪贴板内容。
// 进程启动 / 回到前台时调用，避免把启动前就已存在的剪贴板内容当成一次新的复制。
+ (void)primePasteboard {
    gLastChangeCount = [UIPasteboard generalPasteboard].changeCount;
    gPasteboardPrimed = YES;
}

+ (void)markActive {
    gActiveSince = CACurrentMediaTime();
    [self primePasteboard];
}

+ (void)dismissPanel {
    if (gPanel) {
        [gPanel dismiss];
        gPanel = nil;
    }
}

+ (void)showPanelForText:(NSString *)text {
    [self showPanelForText:text sourceLabel:nil];
}

+ (void)showPanelForText:(NSString *)text sourceLabel:(UILabel *)label {
    NSString *t = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!t.length) return;
    if (![FTConfig copyEnabled]) return;
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) return;

    if (![FTConfig processAllowed]) return;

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
    // 只响应 App 已在前台时发生的剪贴板变化；
    // 启动、从后台回来时把当前 changeCount 作为基线，不弹旧剪贴板内容。
    if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
        [self primePasteboard];
        return;
    }

    UIPasteboard *pb = [UIPasteboard generalPasteboard];
    NSInteger changeCount = pb.changeCount;

    if (!gPasteboardPrimed) {
        gLastChangeCount = changeCount;
        gPasteboardPrimed = YES;
        return;
    }
    if (changeCount == gLastChangeCount) return;
    gLastChangeCount = changeCount;

    // 刚启动/刚回前台的一小段时间内不响应（App 启动时自己写剪贴板等）
    if (gActiveSince <= 0 || CACurrentMediaTime() - gActiveSince < 0.8) return;

    if (![FTConfig popupEnabled]) return;
    if (CACurrentMediaTime() < gSuppressUntil) return;
    if (![FTConfig processAllowed]) return;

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
