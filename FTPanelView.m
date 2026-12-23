#import "FTPanelView.h"
#import "FTEngine.h"
#import "FTTranslator.h"
#import "FTConfig.h"
#import <AVFoundation/AVFoundation.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <objc/runtime.h>

// 越狱环境更可靠的打开方式：LSApplicationWorkspace 的 openSensitiveURL。
// 与 UIApplication openURL 不同，它不受 LSApplicationQueriesSchemes 白名单限制，
// 且能同步返回是否真的发起了跳转（未安装时返回 NO），适合判断"高德有没有打开"。
static BOOL FTPanelOpenURLSensitive(NSURL *url) {
    if (!url) return NO;
    Class WS = NSClassFromString(@"LSApplicationWorkspace");
    if (!WS) return NO;

    id ws = nil;
    @try { ws = ((id (*)(id, SEL))objc_msgSend)(WS, NSSelectorFromString(@"defaultWorkspace")); }
    @catch (NSException *e) { ws = nil; }
    if (!ws) return NO;

    SEL sel = NSSelectorFromString(@"openSensitiveURL:withOptions:");
    if (![ws respondsToSelector:sel]) return NO;
    @try {
        return ((BOOL (*)(id, SEL, id, id))objc_msgSend)(ws, sel, url, nil);
    } @catch (NSException *e) { return NO; }
}

static UIColor *FTHexColor(uint32_t rgb, CGFloat alpha) {
    return [UIColor colorWithRed:((rgb >> 16) & 0xFF) / 255.0
                           green:((rgb >> 8) & 0xFF) / 255.0
                            blue:(rgb & 0xFF) / 255.0
                           alpha:alpha];
}

@interface FTPanelView () <UIGestureRecognizerDelegate>
+ (UIWindow *)keyWindow;
@property (nonatomic, strong) UIView *header;
@property (nonatomic, strong) UILabel *titleLabel;
@property (nonatomic, strong) UIButton *closeButton;
@property (nonatomic, strong) UILabel *originalCaption;
@property (nonatomic, strong) UITextView *originalTextView;
@property (nonatomic, strong) UILabel *translatedCaption;
@property (nonatomic, strong) UITextView *translatedTextView;
@property (nonatomic, strong) UIActivityIndicatorView *spinner;
@property (nonatomic, strong) NSMutableArray<UIButton *> *buttons;
@property (nonatomic, strong) UILabel *toastLabel;
@property (nonatomic, strong) UIView *backdrop;
@property (nonatomic, strong) AVSpeechSynthesizer *synth;
@property (nonatomic, assign) CGPoint lastCenter;
@property (nonatomic, copy) NSString *translatedText;
- (void)tryMapsCandidates:(NSArray<NSString *> *)cands at:(NSUInteger)idx query:(NSString *)q;
@end

@implementation FTPanelView

- (instancetype)initWithText:(NSString *)text {
    CGSize screen = [UIScreen mainScreen].bounds.size;
    CGFloat w = MIN(screen.width - 28.0, 360.0);
    CGFloat h = 428.0;
    CGRect frame = CGRectMake((screen.width - w) / 2.0, (screen.height - h) / 2.0 - 20.0, w, h);
    self = [super initWithFrame:frame];
    if (!self) return nil;

    _originalText = [text copy];
    _buttons = [NSMutableArray array];

    self.backgroundColor = FTHexColor(0x1C1C1E, 0.98);
    self.layer.cornerRadius = 16.0;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 0.5;
    self.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    self.layer.shadowColor = [UIColor blackColor].CGColor;
    self.layer.shadowOpacity = 0.45;
    self.layer.shadowRadius = 22.0;
    self.layer.shadowOffset = CGSizeMake(0, 10);

    [self buildSubviews];
    [self buildGestures];
    [self loadTranslation];
    return self;
}

#pragma mark - UI

- (UILabel *)captionWithText:(NSString *)text {
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    l.textColor = [UIColor colorWithWhite:1.0 alpha:0.45];
    return l;
}

- (UITextView *)textViewWithEditable:(BOOL)editable {
    UITextView *tv = [[UITextView alloc] init];
    tv.backgroundColor = FTHexColor(0x2C2C2E, 1.0);
    tv.textColor = [UIColor whiteColor];
    tv.font = [UIFont systemFontOfSize:14.0];
    tv.layer.cornerRadius = 9.0;
    tv.layer.cornerCurve = kCACornerCurveContinuous;
    tv.textContainerInset = UIEdgeInsetsMake(7, 6, 7, 6);
    tv.editable = editable;
    tv.selectable = YES;
    tv.scrollEnabled = YES;
    tv.showsVerticalScrollIndicator = YES;
    tv.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    tv.textContainer.lineFragmentPadding = 0;
    return tv;
}

- (UIButton *)actionButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.8;
    b.backgroundColor = FTHexColor(0x2C2C2E, 1.0);
    b.layer.cornerRadius = 9.0;
    b.layer.cornerCurve = kCACornerCurveContinuous;
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:b];
    [self.buttons addObject:b];
    return b;
}

- (void)buildSubviews {
    CGFloat w = self.bounds.size.width;

    _header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, w, 46)];
    _header.backgroundColor = [UIColor clearColor];
    [self addSubview:_header];

    _titleLabel = [[UILabel alloc] initWithFrame:CGRectMake(16, 0, w - 70, 46)];
    _titleLabel.text = @"翻译";
    _titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    _titleLabel.textColor = [UIColor whiteColor];
    [_header addSubview:_titleLabel];

    _closeButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _closeButton.frame = CGRectMake(w - 44, 9, 30, 28);
    [_closeButton setImage:[UIImage systemImageNamed:@"xmark"] forState:UIControlStateNormal];
    _closeButton.tintColor = [UIColor colorWithWhite:1.0 alpha:0.6];
    [_closeButton addTarget:self action:@selector(closeTapped) forControlEvents:UIControlEventTouchUpInside];
    [_header addSubview:_closeButton];

    _originalCaption = [self captionWithText:@"原文"];
    _originalCaption.frame = CGRectMake(16, 50, 100, 16);
    [self addSubview:_originalCaption];

    _originalTextView = [self textViewWithEditable:NO];
    _originalTextView.frame = CGRectMake(14, 68, w - 28, 90);
    _originalTextView.text = self.originalText ?: @"";
    [self addSubview:_originalTextView];

    _translatedCaption = [self captionWithText:@"译文"];
    _translatedCaption.frame = CGRectMake(16, 166, 100, 16);
    [self addSubview:_translatedCaption];

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    _spinner.color = [UIColor colorWithWhite:1.0 alpha:0.6];
    _spinner.frame = CGRectMake(w - 40, 162, 24, 24);
    _spinner.hidesWhenStopped = YES;
    [self addSubview:_spinner];

    _translatedTextView = [self textViewWithEditable:NO];
    _translatedTextView.frame = CGRectMake(14, 184, w - 28, 104);
    _translatedTextView.text = @"翻译中…";
    _translatedTextView.textColor = [UIColor colorWithWhite:1.0 alpha:0.45];
    [self addSubview:_translatedTextView];

    CGFloat margin = 14.0;
    CGFloat gap = 8.0;
    CGFloat bw = (w - margin * 2 - gap * 2) / 3.0;
    CGFloat by = 300.0;

    NSArray *titles = @[@"复制原文", @"复制译文", @"替换",
                        @"浏览器", @"导航", @"Filza"];
    NSArray *sels = @[NSStringFromSelector(@selector(copyOriginal)),
                      NSStringFromSelector(@selector(copyTranslated)),
                      NSStringFromSelector(@selector(replaceText)),
                      NSStringFromSelector(@selector(openBrowser)),
                      NSStringFromSelector(@selector(openMaps)),
                      NSStringFromSelector(@selector(openFilza))];
    for (int i = 0; i < titles.count; i++) {
        int row = i / 3, col = i % 3;
        UIButton *b = [self actionButtonWithTitle:titles[i]
                                           action:NSSelectorFromString(sels[i])];
        b.frame = CGRectMake(margin + col * (bw + gap), by + row * 48.0, bw, 40.0);
    }

    _toastLabel = [[UILabel alloc] initWithFrame:CGRectMake(0, self.bounds.size.height - 30, w, 20)];
    _toastLabel.textAlignment = NSTextAlignmentCenter;
    _toastLabel.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    _toastLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
    _toastLabel.text = @"长按标题可拖动 · 双指捏合缩放";
    [self addSubview:_toastLabel];
}

- (void)buildGestures {
    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handlePan:)];
    [_header addGestureRecognizer:pan];

    UIPinchGestureRecognizer *pinch = [[UIPinchGestureRecognizer alloc] initWithTarget:self action:@selector(handlePinch:)];
    pinch.delegate = self;
    [self addGestureRecognizer:pinch];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    if ([g isKindOfClass:[UIPinchGestureRecognizer class]]) {
        return ![touch.view isKindOfClass:[UITextView class]];
    }
    return YES;
}

- (void)handlePan:(UIPanGestureRecognizer *)g {
    CGPoint p = [g translationInView:self.superview];
    CGPoint c = self.center;
    self.center = CGPointMake(c.x + p.x, c.y + p.y);
    [g setTranslation:CGPointZero inView:self.superview];

    if (g.state == UIGestureRecognizerStateEnded) {
        // 控制在屏幕内，且不进入状态栏/灵动岛安全区
        CGRect superBounds = self.superview.bounds;
        CGFloat safeTop = self.superview.safeAreaInsets.top;
        CGRect f = self.frame;
        CGFloat minX = f.size.width / 2, maxX = superBounds.size.width - f.size.width / 2;
        CGFloat minY = safeTop + f.size.height / 2, maxY = superBounds.size.height - f.size.height / 2;
        self.center = CGPointMake(MIN(MAX(self.center.x, minX), MAX(minX, maxX)),
                                  MIN(MAX(self.center.y, minY), MAX(minY, maxY)));
    }
}

- (void)handlePinch:(UIPinchGestureRecognizer *)g {
    CGFloat s = self.transform.a * g.scale;
    s = MIN(MAX(s, 0.72), 1.5);
    self.transform = CGAffineTransformMakeScale(s, s);
    g.scale = 1.0;
}

#pragma mark - 展示 / 关闭

- (void)show {
    UIWindow *window = [self.class keyWindow];
    if (!window) return;

    // 默认放在屏幕上半部分，并落在窗口安全区之下（避开状态栏与灵动岛）
    CGRect wb = window.bounds;
    CGFloat top = window.safeAreaInsets.top;
    CGFloat margin = 12.0;
    CGFloat pw = self.bounds.size.width;
    CGFloat ph = self.bounds.size.height;
    CGFloat x = (wb.size.width - pw) / 2.0;
    CGFloat y = top + margin;
    if (y + ph > wb.size.height) y = MAX(top + margin, wb.size.height - ph - margin);
    self.frame = CGRectMake(x, y, pw, ph);

    // 背景捕获层：轻点弹窗外任意位置即隐藏
    _backdrop = [[UIView alloc] initWithFrame:window.bounds];
    _backdrop.backgroundColor = [UIColor clearColor];
    UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self
                                                                          action:@selector(closeTapped)];
    tap.cancelsTouchesInView = NO;
    [_backdrop addGestureRecognizer:tap];
    [window addSubview:_backdrop];

    [window addSubview:self];
    self.alpha = 0;
    self.transform = CGAffineTransformMakeScale(0.94, 0.94);
    [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseOut animations:^{
        self.alpha = 1;
        self.transform = CGAffineTransformIdentity;
    } completion:nil];
}

+ (UIWindow *)keyWindow {
    UIApplication *app = [UIApplication sharedApplication];
    if (@available(iOS 13.0, *)) {
        for (UIScene *scene in app.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            UIWindowScene *ws = (UIWindowScene *)scene;
            if (ws.activationState != UISceneActivationStateForegroundActive) continue;
            for (UIWindow *w in ws.windows) {
                if (w.isKeyWindow) return w;
            }
        }
        for (UIScene *scene in app.connectedScenes) {
            if (![scene isKindOfClass:[UIWindowScene class]]) continue;
            for (UIWindow *w in ((UIWindowScene *)scene).windows) {
                if (w.isKeyWindow) return w;
            }
        }
    }
    return app.windows.firstObject;
}

- (void)closeTapped {
    [self dismiss];
}

- (void)dismiss {
    [self.synth stopSpeakingAtBoundary:AVSpeechBoundaryImmediate];
    [_backdrop removeFromSuperview];
    _backdrop = nil;
    [UIView animateWithDuration:0.18 animations:^{
        self.alpha = 0;
        self.transform = CGAffineTransformMakeScale(0.94, 0.94);
    } completion:^(BOOL finished) {
        [self removeFromSuperview];
    }];
}

#pragma mark - 翻译

- (void)loadTranslation {
    if (![FTConfig autoTranslate]) {
        self.translatedTextView.text = @"（未开启自动翻译）";
        return;
    }
    [self.spinner startAnimating];
    __weak typeof(self) weakSelf = self;
    [FTTranslator translate:self.originalText completion:^(NSString *translated, NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self.spinner stopAnimating];
        if (translated.length) {
            self.translatedText = translated;
            self.translatedTextView.textColor = [UIColor whiteColor];
            self.translatedTextView.text = translated;
        } else {
            self.translatedText = nil;
            self.translatedTextView.textColor = FTHexColor(0xFF6B6B, 1.0);
            self.translatedTextView.text = error.localizedDescription ?: @"翻译失败";
        }
    }];
}

#pragma mark - 按钮动作

- (void)toast:(NSString *)text {
    self.toastLabel.text = text;
    self.toastLabel.textColor = FTHexColor(0x34C759, 1.0);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        self.toastLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.55];
        self.toastLabel.text = @"长按标题可拖动 · 双指捏合缩放";
    });
}

- (void)copyOriginal {
    [UIPasteboard generalPasteboard].string = self.originalText ?: @"";
    [self toast:@"已复制原文"];
}

- (void)copyTranslated {
    NSString *t = self.translatedText;
    if (!t.length) {
        [self toast:@"暂无译文"];
        return;
    }
    [UIPasteboard generalPasteboard].string = t;
    [self toast:@"已复制译文"];
}

- (void)replaceText {
    NSString *t = self.translatedText;
    if (!t.length) {
        [self toast:@"暂无译文，无法替换"];
        return;
    }
    NSString *orig = self.originalText;
    if (!orig.length) return;

    // 持久化映射：原文 -> 译文。这样该 label 重新 setText 原文时会自动显示译文。
    [FTConfig setReplacement:t forText:orig];

    // 立即替换当前来源 label 的文本
    BOOL replaced = NO;
    UILabel *label = self.sourceLabel;
    if ((!label || !label.superview) && orig.length) {
        // 长按命中的常是 cell/容器，或者从编辑菜单进来根本没有 label，这里按文字兜底找
        label = [FTEngine labelWithText:orig inWindow:[self.class keyWindow]];
    }
    if (label && label.superview) {
        label.text = t;
        [label setNeedsLayout];
        [label.superview layoutIfNeeded];
        replaced = YES;
    }

    [self toast:replaced ? @"已替换为译文" : @"已保存映射（此界面文字不是 UILabel，无法就地替换）"];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self dismiss];
    });
}

- (NSString *)trimmedOriginal {
    return [self.originalText stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

- (void)openURLString:(NSString *)str {
    NSURL *url = [NSURL URLWithString:str];
    if (!url) return;
    if (FTPanelOpenURLSensitive(url)) return;
    [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:nil];
}

- (NSString *)encoded:(NSString *)s {
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
                               @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:allowed] ?: @"";
}

- (void)openBrowser {
    NSString *text = [self trimmedOriginal];
    if (!text.length) return;
    NSString *lower = text.lowercaseString;
    if ([lower hasPrefix:@"http://"] || [lower hasPrefix:@"https://"]) {
        [self openURLString:text];
        return;
    }
    [self openURLString:[NSString stringWithFormat:@"https://www.baidu.com/s?word=%@", [self encoded:text]]];
}

// 系统地图兜底
- (void)openAppleMapsQuery:(NSString *)q {
    NSString *s = [NSString stringWithFormat:@"maps://maps.apple.com/?q=%@", q];
    NSURL *apple = [NSURL URLWithString:s];
    if (!apple) return;
    if (FTPanelOpenURLSensitive(apple)) return;

    [[UIApplication sharedApplication] openURL:apple options:@{} completionHandler:^(BOOL ok) {
        if (!ok) {
            NSURL *web = [NSURL URLWithString:
                [NSString stringWithFormat:@"https://maps.apple.com/?q=%@", q]];
            if (web) [[UIApplication sharedApplication] openURL:web options:@{} completionHandler:nil];
        }
    }];
}

- (void)openMaps {
    NSString *text = [self trimmedOriginal];
    if (!text.length) return;
    NSString *q = [self encoded:text];

    // 只做"路线规划"，不直接开始导航（官方 URI API：
    // https://lbs.amap.com/api/amap-mobile/guide/ios/route）：
    // 1) path  路线规划：落在"起点 → 目的地"的选路页，由用户自己点开始导航
    // 2) poi   地点搜索：目的地详情页（path 不可用时的兜底）
    // 3) Apple 地图兜底
    // 注意：不要用 keywordNavi / navi（会直接开始导航），也不要加入 Android 的
    // amapuri:// scheme —— 高德 iOS 端不认识它，收到后只会停在首页。
    NSArray<NSString *> *cands = @[
        [NSString stringWithFormat:
            @"iosamap://path?sourceApplication=FTNavTranslate&dname=%@&dev=0&t=0", q],
        [NSString stringWithFormat:
            @"iosamap://poi?sourceApplication=FTNavTranslate&name=%@&keywords=%@&dev=0", q, q],
    ];
    [self tryMapsCandidates:cands at:0 query:q];
}

- (void)tryMapsCandidates:(NSArray<NSString *> *)cands at:(NSUInteger)idx query:(NSString *)q {
    if (idx >= cands.count) {
        // scheme 全部失效 -> 用系统地图直接搜索目的地（不要裸拉高德首页）
        [self toast:@"高德未响应，已改用系统地图"];
        [self openAppleMapsQuery:q];
        return;
    }

    NSURL *u = [NSURL URLWithString:cands[idx]];
    if (!u) { [self tryMapsCandidates:cands at:idx + 1 query:q]; return; }

    __weak typeof(self) weakSelf = self;

    // 1) 私有接口：不受 LSApplicationQueriesSchemes 白名单限制，未安装时同步返回 NO
    if (!FTPanelOpenURLSensitive(u)) {
        // 2) 标准 openURL 兜底
        [[UIApplication sharedApplication] openURL:u options:@{} completionHandler:nil];
    }
    [self toast:@"正在打开高德地图"];

    // 轮询 applicationState，最长 4 秒：只要高德把当前 App 切到后台就算成功。
    // 高德冷启动经常超过 2 秒，之前只等 1.2 秒就发下一个 scheme，
    // 结果高德真正启动后收到的是最后一个（无效的）URL，于是只落在首页。
    __block NSInteger elapsed = 0;
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0,
                                                     dispatch_get_main_queue());
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW,
                              (int64_t)(0.25 * NSEC_PER_SEC), 0);
    dispatch_source_set_event_handler(timer, ^{
        elapsed += 250;
        if ([UIApplication sharedApplication].applicationState != UIApplicationStateActive) {
            dispatch_source_cancel(timer);   // 已切到高德，成功
            return;
        }
        if (elapsed >= 4000) {
            dispatch_source_cancel(timer);
            [weakSelf tryMapsCandidates:cands at:idx + 1 query:q];
        }
    });
    dispatch_resume(timer);
}

- (void)openFilza {
    NSString *text = [self trimmedOriginal];
    NSString *urlStr = @"filza:///var/mobile/Documents/";
    if ([text hasPrefix:@"/"]) {
        urlStr = [@"filza://" stringByAppendingString:text];
    }
    NSURL *url = [NSURL URLWithString:urlStr];
    if (url && FTPanelOpenURLSensitive(url)) return;
    [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:^(BOOL ok) {
        if (!ok) {
            NSURL *root = [NSURL URLWithString:@"filza://"];
            if (root) [[UIApplication sharedApplication] openURL:root options:@{} completionHandler:nil];
        }
    }];
}

@end
