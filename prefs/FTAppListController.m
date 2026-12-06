#import "FTAppListController.h"
#import <objc/runtime.h>
#import <objc/message.h>

static NSString *const kAppStatesKey = @"应用启用状态";
static NSString *const kPrefsDomain = @"cn.ft.navtranslate";

// 给 PSButtonCell 挂动作。
// 关键：libprefs 的 PSSpecifier 真正读的是 `SEL action` 这个 ivar（-action / -setAction:），
// 只 setProperty:forKey:@"action" 写进 properties 字典，-action 仍然返回 NULL，
// 点击按钮就什么都不会发生。这里两条路都写，兼容不同版本的 libprefs。
static void FTApplyButtonAction(PSSpecifier *spec, SEL action) {
    if (!spec || !action) return;
    [spec setProperty:NSStringFromSelector(action) forKey:@"action"];
    SEL setter = NSSelectorFromString(@"setAction:");
    if ([spec respondsToSelector:setter]) {
        @try { ((void (*)(id, SEL, SEL))objc_msgSend)(spec, setter, action); }
        @catch (NSException *e) {}
    }
}

// LSApplicationWorkspace 私有接口（运行时由系统提供）
@interface LSApplicationProxy : NSObject
@property (nonatomic, readonly) NSString *applicationIdentifier;
@property (nonatomic, readonly) NSString *localizedName;
@property (nonatomic, readonly) NSURL *bundleURL;
@end

@interface LSApplicationWorkspace : NSObject
+ (instancetype)defaultWorkspace;
- (NSArray<LSApplicationProxy *> *)allApplications;
@end

@interface UIImage (FTPrivate)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier
                                               format:(NSInteger)format
                                                scale:(CGFloat)scale;
@end

@interface FTAppListController () <UISearchBarDelegate>
@property (nonatomic, strong) NSArray *allSpecifiers;
@property (nonatomic, strong) NSArray<NSString *> *appBundleIds;
@property (nonatomic, strong) NSDictionary *states;
- (UITableView *)ft_safeTableView;
- (void)ft_reloadTable;
- (void)buildBatchBarButton;
- (void)ft_toast:(NSString *)text;
@end

@implementation FTAppListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"应用开关";

    // 崩溃修复：roothide / Dopamine 的 libprefs 中，PSListController 运行时并不保证
    // 响应 -tableView（编译期头文件把它声明成 UITableViewController 子类只是假象）。
    // 直接写 self.tableView 会向 self 发送 tableView，导致
    // "unrecognized selector sent to instance" → SIGABRT。
    // 这里改为运行时探测 + KVC + 异常保护，拿不到就退到导航栏，绝不触碰 self.tableView。
    UITableView *tv = [self ft_safeTableView];

    CGFloat width = self.view.bounds.size.width;
    if (width <= 0) width = [UIScreen mainScreen].bounds.size.width - 40;
    UISearchBar *searchBar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, width, 44)];
    searchBar.placeholder = @"搜索应用名称或 Bundle ID";
    searchBar.delegate = self;
    if (tv) {
        tv.tableHeaderView = searchBar;
    } else {
        searchBar.frame = CGRectMake(0, 0, 260, 44);
        self.navigationItem.titleView = searchBar;
    }

    [self buildBatchBarButton];

    [self reloadAppSpecifiers];
}

// 导航栏「批量」入口：不依赖 libprefs 的按钮 cell 机制，保证一键全开/全关始终可用。
- (void)buildBatchBarButton {
    if (@available(iOS 14.0, *)) {
        __weak typeof(self) weakSelf = self;
        UIAction *on = [UIAction actionWithTitle:@"全部开启"
                                          image:[UIImage systemImageNamed:@"checkmark.circle"]
                                     identifier:nil
                                        handler:^(__kindof UIAction *a) {
            [weakSelf enableAllApps];
        }];
        UIAction *off = [UIAction actionWithTitle:@"全部关闭"
                                           image:[UIImage systemImageNamed:@"xmark.circle"]
                                      identifier:nil
                                         handler:^(__kindof UIAction *a) {
            [weakSelf disableAllApps];
        }];
        UIMenu *menu = [UIMenu menuWithTitle:@"批量设置" children:@[on, off]];
        UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithTitle:@"批量"
                                                                 style:UIBarButtonItemStylePlain
                                                                target:nil
                                                                action:nil];
        item.menu = menu;
        self.navigationItem.rightBarButtonItem = item;
    } else {
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithTitle:@"全开"
                                             style:UIBarButtonItemStylePlain
                                            target:self
                                            action:@selector(enableAllApps)];
    }
}

// 运行时安全地获取内部 tableView：先探测公开 getter，再退回 KVC 读 _tableView ivar。
- (UITableView *)ft_safeTableView {
    UITableView *tv = nil;
    @try {
        if ([self respondsToSelector:@selector(tableView)]) {
            id t = [self performSelector:@selector(tableView)];
            if ([t isKindOfClass:[UITableView class]]) tv = t;
        }
        if (!tv) {
            id t = [self valueForKey:@"_tableView"];
            if ([t isKindOfClass:[UITableView class]]) tv = t;
        }
    } @catch (NSException *exception) {
        tv = nil;
    }
    return tv;
}

- (NSDictionary *)loadStates {
    CFStringRef domain = (__bridge CFStringRef)kPrefsDomain;
    CFPropertyListRef raw = CFPreferencesCopyAppValue((__bridge CFStringRef)kAppStatesKey, domain);
    NSDictionary *d = (__bridge_transfer NSDictionary *)raw;
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
}

// 兜底枚举：直接扫描 App 容器目录、读 Info.plist。
// 部分 roothide / 特殊环境下，LSApplicationWorkspace 在设置进程里会返回空列表，
// 导致"应用开关"页一片空白。这条路径不依赖任何私有 framework。
+ (void)collectAppsFromBundleContainersInto:(NSMutableArray<NSDictionary *> *)apps
                              existingIdent:(NSMutableSet<NSString *> *)existing {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *roots = @[
        @"/var/mobile/Containers/Bundle/Application",
        @"/private/var/mobile/Containers/Bundle/Application",
        @"/var/jb/var/mobile/Containers/Bundle/Application",
    ];
    for (NSString *root in roots) {
        NSArray *uuids = [fm contentsOfDirectoryAtPath:root error:nil];
        for (NSString *u in uuids) {
            NSString *dir = [root stringByAppendingPathComponent:u];
            for (NSString *entry in [fm contentsOfDirectoryAtPath:dir error:nil]) {
                if (![entry hasSuffix:@".app"]) continue;
                NSString *appPath = [dir stringByAppendingPathComponent:entry];
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
                                      [appPath stringByAppendingPathComponent:@"Info.plist"]];
                if (![info isKindOfClass:[NSDictionary class]]) continue;
                NSString *bid = info[@"CFBundleIdentifier"];
                if (!bid.length || [bid hasPrefix:@"com.apple."]) continue; // 系统自带 App 不列出
                if ([info objectForKey:@"NSExtension"]) continue;           // App 扩展不列出
                if ([existing containsObject:bid]) continue;

                NSString *name = info[@"CFBundleDisplayName"];
                if (![name isKindOfClass:[NSString class]] || !name.length)
                    name = info[@"CFBundleName"];
                if (![name isKindOfClass:[NSString class]] || !name.length) name = bid;

                UIImage *icon = nil;
                @try {
                    NSArray *iconFiles = info[@"CFBundleIcons"][@"CFBundlePrimaryIcon"][@"CFBundleIconFiles"];
                    if (![iconFiles isKindOfClass:[NSArray class]] || !iconFiles.count) {
                        iconFiles = info[@"CFBundleIconFiles"];
                    }
                    for (NSString *base in iconFiles) {
                        if (![base isKindOfClass:[NSString class]]) continue;
                        for (NSString *cand in @[base,
                                                 [base stringByAppendingString:@"@2x"],
                                                 [base stringByAppendingString:@"@3x"]]) {
                            NSString *p = [appPath stringByAppendingPathComponent:cand];
                            icon = [UIImage imageWithContentsOfFile:[p stringByAppendingPathExtension:@"png"]];
                            if (!icon) icon = [UIImage imageWithContentsOfFile:p];
                            if (icon) break;
                        }
                        if (icon) break;
                    }
                } @catch (NSException *e) { icon = nil; }

                [apps addObject:@{@"id": bid, @"name": name, @"icon": icon ?: [NSNull null]}];
                [existing addObject:bid];
            }
        }
        if (apps.count) break; // 第一个可用的根目录扫到就够了
    }
}

// 枚举已安装 App，构造 specifier
- (void)reloadAppSpecifiers {
    self.states = [self loadStates];

    NSMutableArray *apps = [NSMutableArray array];           // 每项: @{@"id":..., @"name":..., @"icon":...}
    NSMutableArray *ids = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];

    Class WSClass = objc_getClass("LSApplicationWorkspace");
    id workspace = [WSClass respondsToSelector:@selector(defaultWorkspace)] ? [WSClass defaultWorkspace] : nil;
    NSArray *proxies = [workspace respondsToSelector:@selector(allApplications)] ? [workspace allApplications] : @[];

    for (LSApplicationProxy *p in proxies) {
        NSString *bid = p.applicationIdentifier;
        NSString *name = p.localizedName;
        if (!bid.length) continue;
        if (!name.length) name = bid;

        UIImage *icon = nil;
        // 用私有 API 取 App 图标（NSInvocation 传 3 个参数），失败则忽略
        @try {
            Class UIImageClass = [UIImage class];
            SEL iconSEL = @selector(_applicationIconImageForBundleIdentifier:format:scale:);
            if ([UIImageClass respondsToSelector:iconSEL]) {
                NSMethodSignature *sig = [UIImageClass methodSignatureForSelector:iconSEL];
                NSInvocation *inv = [NSInvocation invocationWithMethodSignature:sig];
                [inv setSelector:iconSEL];
                [inv setTarget:UIImageClass];
                NSString *b = bid;
                NSInteger format = 0;
                CGFloat scale = [UIScreen mainScreen].scale;
                [inv setArgument:&b atIndex:2];
                [inv setArgument:&format atIndex:3];
                [inv setArgument:&scale atIndex:4];
                [inv invoke];
                UIImage __unsafe_unretained *result = nil;
                [inv getReturnValue:&result];
                icon = result;
            }
        } @catch (NSException *e) {
            icon = nil;
        }
        if (!icon) {
            // 备用：从 bundle 的 Info.plist 解析图标
            @try {
                NSString *iconPath = [p.bundleURL.path stringByAppendingPathComponent:@"Info.plist"];
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:iconPath];
                NSString *iconName = info[@"CFBundleIconFile"];
                if (!iconName.length) {
                    NSArray *files = info[@"CFBundleIcons"][@"CFBundlePrimaryIcon"][@"CFBundleIconFiles"];
                    iconName = files.firstObject;
                }
                if (iconName.length) {
                    NSString *full = [p.bundleURL.path stringByAppendingPathComponent:iconName];
                    icon = [UIImage imageWithContentsOfFile:full];
                    if (!icon) {
                        NSString *full2 = [full stringByAppendingString:@"@2x.png"];
                        icon = [UIImage imageWithContentsOfFile:full2];
                    }
                }
            } @catch (NSException *e) {
                icon = nil;
            }
        }

        [apps addObject:@{@"id": bid, @"name": name, @"icon": icon ?: [NSNull null]}];
        [ids addObject:bid];
        [seen addObject:bid];
    }

    // 兜底：workspace 枚举失败（roothide 下常见）→ 直接扫 App 容器目录
    if (apps.count == 0) {
        [FTAppListController collectAppsFromBundleContainersInto:apps existingIdent:seen];
        for (NSDictionary *a in apps) [ids addObject:a[@"id"]];
    }

    // 按名称排序
    [apps sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] compare:b[@"name"] options:NSCaseInsensitiveSearch];
    }];
    self.appBundleIds = [apps valueForKey:@"id"];

    NSMutableArray *specs = [NSMutableArray array];

    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:
        @"开关打开 = 插件在此 App 生效，关闭 = 不生效。默认全部开启（装上即用）。"];
    [specs addObject:group];

    // 一键全开 / 全关（放在 App 列表前面）
    PSSpecifier *allOn = [PSSpecifier preferenceSpecifierNamed:@"一键全部开启"
                                                        target:self
                                                           set:NULL
                                                           get:NULL
                                                        detail:nil
                                                          cell:PSButtonCell
                                                          edit:nil];
    FTApplyButtonAction(allOn, @selector(enableAllApps));
    [allOn setProperty:@"ft_action_all_on" forKey:@"key"];
    [specs addObject:allOn];

    PSSpecifier *allOff = [PSSpecifier preferenceSpecifierNamed:@"一键全部关闭"
                                                         target:self
                                                            set:NULL
                                                            get:NULL
                                                         detail:nil
                                                           cell:PSButtonCell
                                                           edit:nil];
    FTApplyButtonAction(allOff, @selector(disableAllApps));
    [allOff setProperty:@"ft_action_all_off" forKey:@"key"];
    [specs addObject:allOff];

    for (NSDictionary *app in apps) {
        NSString *bid = app[@"id"];
        NSString *name = app[@"name"];
        UIImage *icon = app[@"icon"] == [NSNull null] ? nil : app[@"icon"];

        PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:name
                                                           target:self
                                                              set:@selector(setPreferenceValue:specifier:)
                                                              get:@selector(readPreferenceValue:)
                                                           detail:nil
                                                             cell:PSSwitchCell
                                                             edit:nil];
        [spec setProperty:bid forKey:@"key"];
        [spec setProperty:@YES forKey:@"default"]; // 默认全部开启（装上即用）
        if (icon) [spec setProperty:icon forKey:@"iconImage"];
        [specs addObject:spec];
    }

    self.allSpecifiers = specs;
    [self setSpecifiers:specs];
    [self ft_reloadTable];
}

// 刷新表格：setSpecifiers 在部分 libprefs 版本里不会自动 reload。
- (void)ft_reloadTable {
    UITableView *tv = [self ft_safeTableView];
    if (tv) { [tv reloadData]; return; }
    @try { [self reloadSpecifiers]; } @catch (NSException *e) {}
}

#pragma mark - 自定义读写（走同一个 Preferences domain）

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    NSString *bid = [specifier propertyForKey:@"key"];
    if (!bid.length) return @YES;
    NSDictionary *states = [self loadStates];
    id v = states[bid];
    if (!v) return @YES; // 默认开启（装上即用）
    if ([v isKindOfClass:[NSNumber class]]) return v;
    if ([v isKindOfClass:[NSString class]]) return @([v boolValue]);
    return @YES;
}

#pragma mark - 一键全开 / 全关

- (void)setAllApps:(BOOL)enabled {
    NSMutableDictionary *states = [[self loadStates] mutableCopy] ?: [NSMutableDictionary dictionary];
    for (NSString *bid in self.appBundleIds) {
        if ([bid isKindOfClass:[NSString class]] && bid.length) states[bid] = @(enabled);
    }
    CFStringRef domain = (__bridge CFStringRef)kPrefsDomain;
    CFPreferencesSetAppValue((__bridge CFStringRef)kAppStatesKey,
                             (__bridge CFPropertyListRef)states, domain);
    CFPreferencesAppSynchronize(domain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                          CFSTR("cn.ft.navtranslate.changed"),
                                          NULL, NULL, true);

    // 一键操作后只需刷新开关状态，不必重新枚举整个 App 列表（那样会卡好几秒）
    self.states = states;
    [self ft_reloadTable];
    [self ft_toast:enabled ? @"已全部开启" : @"已全部关闭"];
}

// 轻量提示，让用户能立刻确认按钮确实生效了
- (void)ft_toast:(NSString *)text {
    if (!text.length) return;
    UILabel *l = [[UILabel alloc] init];
    l.text = text;
    l.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    l.textColor = [UIColor whiteColor];
    l.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.82];
    l.textAlignment = NSTextAlignmentCenter;
    l.layer.cornerRadius = 10.0;
    l.clipsToBounds = YES;
    [l sizeToFit];

    CGFloat w = l.bounds.size.width + 30.0;
    CGFloat h = 40.0;
    CGSize v = self.view.bounds.size;
    l.frame = CGRectMake((v.width - w) / 2.0, v.height - 140.0, w, h);
    l.alpha = 0.0;
    [self.view addSubview:l];

    [UIView animateWithDuration:0.18 animations:^{
        l.alpha = 1.0;
    } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.3 delay:1.1 options:0 animations:^{
            l.alpha = 0.0;
        } completion:^(BOOL f2) {
            [l removeFromSuperview];
        }];
    }];
}

// 兜底 1：libprefs 若走 performActionForSpecifier:，在这里直接分发。
- (void)performActionForSpecifier:(PSSpecifier *)specifier {
    NSString *name = [specifier propertyForKey:@"action"];
    if ([name isKindOfClass:[NSString class]]) {
        if ([name isEqualToString:@"enableAllApps"]) { [self enableAllApps]; return; }
        if ([name isEqualToString:@"disableAllApps"]) { [self disableAllApps]; return; }
    }
    struct objc_super su = { self, [PSListController class] };
    if ([PSListController instancesRespondToSelector:_cmd]) {
        ((void (*)(struct objc_super *, SEL, id))objc_msgSendSuper)(&su, _cmd, specifier);
    }
}

// 兜底 2：某些 libprefs 版本点 PSButtonCell 只走 tableView 代理，不触发 action。
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    PSSpecifier *spec = nil;
    NSArray *specs = [self specifiers];
    if (indexPath.row >= 0 && indexPath.row < (NSInteger)specs.count) {
        spec = specs[indexPath.row];
    }
    NSString *name = [spec propertyForKey:@"action"];
    if ([name isKindOfClass:[NSString class]] &&
        ([name isEqualToString:@"enableAllApps"] || [name isEqualToString:@"disableAllApps"])) {
        if ([name isEqualToString:@"enableAllApps"]) [self enableAllApps];
        else [self disableAllApps];
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        return;
    }

    struct objc_super su = { self, [PSListController class] };
    if ([PSListController instancesRespondToSelector:_cmd]) {
        ((void (*)(struct objc_super *, SEL, id, id))objc_msgSendSuper)(&su, _cmd, tableView, indexPath);
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

- (void)enableAllApps {
    [self setAllApps:YES];
}

- (void)disableAllApps {
    [self setAllApps:NO];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSString *bid = [specifier propertyForKey:@"key"];
    if (!bid.length) return;
    BOOL enabled = [value isKindOfClass:[NSNumber class]] ? [value boolValue] : [value boolValue];

    NSMutableDictionary *states = [[self loadStates] mutableCopy] ?: [NSMutableDictionary dictionary];
    states[bid] = @(enabled);
    self.states = states;

    CFStringRef domain = (__bridge CFStringRef)kPrefsDomain;
    CFPreferencesSetAppValue((__bridge CFStringRef)kAppStatesKey,
                             (__bridge CFPropertyListRef)states, domain);
    CFPreferencesAppSynchronize(domain);

    // 通知 tweak 进程重新读取偏好（无需重启 App）
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                          CFSTR("cn.ft.navtranslate.changed"),
                                          NULL, NULL, true);
}

#pragma mark - 搜索

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    if (!searchText.length) {
        [self setSpecifiers:self.allSpecifiers];
        return;
    }
    NSString *q = searchText.lowercaseString;
    NSMutableArray *filtered = [NSMutableArray array];
    for (PSSpecifier *spec in self.allSpecifiers) {
        // 安全判断是否为分组 cell，避免运行时 PSSpecifier 不响应 cellType 时崩溃
        BOOL isGroup = NO;
        @try {
            if ([spec respondsToSelector:@selector(cellType)]) {
                isGroup = (spec.cellType == PSGroupCell);
            } else {
                id cell = [spec propertyForKey:@"cell"];
                isGroup = ([cell isKindOfClass:[NSString class]] && [cell isEqualToString:@"PSGroupCell"]);
            }
        } @catch (NSException *e) {
            isGroup = NO;
        }
        if (isGroup) continue;
        NSString *bid = [[spec propertyForKey:@"key"] lowercaseString] ?: @"";
        NSString *name = [spec.name lowercaseString] ?: @"";
        if ([name containsString:q] || [bid containsString:q]) {
            [filtered addObject:spec];
        }
    }
    [self setSpecifiers:filtered];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

@end
