#import "FTAppListController.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdlib.h>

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

// roothide 环境下，jbroot 前缀通过环境变量注入
static NSString *FTJBRootPrefix(void) {
    const char *p = getenv("JBROOT");
    if (p && strlen(p)) return [NSString stringWithUTF8String:p];
    return @"";
}

#pragma mark - 应用枚举

// 策略 1：LSApplicationWorkspace（正常环境最快最全）
static NSArray<NSDictionary<NSString *, id> *> *FTEnumAppsViaWorkspace(void) {
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray array];
    @try {
        Class WSClass = objc_getClass("LSApplicationWorkspace");
        if (!WSClass) return out;
        id workspace = [WSClass respondsToSelector:@selector(defaultWorkspace)]
                           ? [WSClass defaultWorkspace] : nil;
        if (!workspace) return out;
        NSArray *proxies = [workspace respondsToSelector:@selector(allApplications)]
                                ? [workspace allApplications] : @[];
        for (LSApplicationProxy *p in proxies) {
            NSString *bid = p.applicationIdentifier;
            NSString *name = p.localizedName;
            if (!bid.length) continue;
            if (!name.length) name = bid;
            [out addObject:@{@"id": bid, @"name": name}];
        }
    } @catch (NSException *e) {}
    return out;
}

// 策略 2：直接扫描 App 包容器目录读 Info.plist。
// 注意：iOS 8 之后的 App 包在 /var/containers/Bundle/Application（不是 /var/mobile/...）。
static UIImage *FTIconFromAppDir(NSString *appPath, NSDictionary *info) {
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
    return icon;
}

static NSArray<NSDictionary<NSString *, id> *> *FTEnumAppsViaFilesystem(void) {
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSFileManager *fm = [NSFileManager defaultManager];

    NSString *jb = FTJBRootPrefix();
    NSMutableArray<NSString *> *roots = [NSMutableArray array];
    for (NSString *r in @[@"/var/containers/Bundle/Application",           // iOS 8+ 正确路径
                          @"/private/var/containers/Bundle/Application",
                          @"/var/mobile/Containers/Bundle/Application",    // 旧版兼容
                          @"/var/jb/var/containers/Bundle/Application",    // rootless/roothide
                          @"/var/jb/var/mobile/Containers/Bundle/Application"]) {
        [roots addObject:r];
        if (jb.length) [roots addObject:[jb stringByAppendingString:r]];
    }

    for (NSString *root in roots) {
        NSArray *uuids = [fm contentsOfDirectoryAtPath:root error:nil];
        if (!uuids.count) continue;
        for (NSString *u in uuids) {
            NSString *dir = [root stringByAppendingPathComponent:u];
            NSArray *entries = [fm contentsOfDirectoryAtPath:dir error:nil];
            for (NSString *entry in entries) {
                if (![entry hasSuffix:@".app"]) continue;
                NSString *appPath = [dir stringByAppendingPathComponent:entry];
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
                                      [appPath stringByAppendingPathComponent:@"Info.plist"]];
                if (![info isKindOfClass:[NSDictionary class]]) continue;
                NSString *bid = info[@"CFBundleIdentifier"];
                if (!bid.length || [bid hasPrefix:@"com.apple."]) continue; // 系统自带 App 不列出
                if ([info objectForKey:@"NSExtension"]) continue;           // App 扩展不列出
                if ([seen containsObject:bid]) continue;

                NSString *name = info[@"CFBundleDisplayName"];
                if (![name isKindOfClass:[NSString class]] || !name.length)
                    name = info[@"CFBundleName"];
                if (![name isKindOfClass:[NSString class]] || !name.length) name = bid;

                UIImage *icon = FTIconFromAppDir(appPath, info);
                [out addObject:@{@"id": bid,
                                 @"name": name,
                                 @"icon": icon ?: [NSNull null]}];
                [seen addObject:bid];
            }
        }
    }
    return out;
}

#pragma mark - 控制器

@interface FTAppListController () <UISearchResultsUpdating>
@property (nonatomic, strong) NSArray *allSpecifiers;
@property (nonatomic, strong) NSArray<NSString *> *appBundleIds;
@property (nonatomic, strong) NSDictionary *states;
@property (nonatomic, strong) UISearchController *searchController;
- (UITableView *)ft_safeTableView;
- (void)ft_reloadTable;
- (void)buildBatchBarButton;
- (void)ft_toast:(NSString *)text;
@end

@implementation FTAppListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"应用开关";
    [self setupSearch];
    [self buildBatchBarButton];
    [self reloadAppSpecifiers];
}

// iOS 17 风格：搜索框收进导航栏，下拉即出，不再占一整行
- (void)setupSearch {
    if (@available(iOS 11.0, *)) {
        UISearchController *sc = [[UISearchController alloc] initWithSearchResultsController:nil];
        sc.searchResultsUpdater = self;
        sc.obscuresBackgroundDuringPresentation = NO;
        sc.searchBar.placeholder = @"搜索应用名称或 Bundle ID";
        self.navigationItem.searchController = sc;
        self.navigationItem.hidesSearchBarWhenScrolling = NO;
        self.definesPresentationContext = YES;
        self.searchController = sc;
    }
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
        UIAction *reload = [UIAction actionWithTitle:@"重新加载应用列表"
                                              image:[UIImage systemImageNamed:@"arrow.clockwise"]
                                         identifier:nil
                                            handler:^(__kindof UIAction *a) {
            [weakSelf reloadAppSpecifiers];
        }];
        UIMenu *menu = [UIMenu menuWithTitle:@"批量设置" children:@[on, off, reload]];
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

// 枚举已安装 App，构造 specifier
- (void)reloadAppSpecifiers {
    self.states = [self loadStates];

    // 策略 1：LSApplicationWorkspace
    NSArray<NSDictionary<NSString *, id> *> *apps = FTEnumAppsViaWorkspace();
    // 策略 2：文件系统扫描（roothide 等环境下 workspace 常返回空）
    if (apps.count == 0) {
        apps = FTEnumAppsViaFilesystem();
    }

    // 按名称排序
    NSMutableArray *sorted = [apps mutableCopy];
    [sorted sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] compare:b[@"name"] options:NSCaseInsensitiveSearch];
    }];
    apps = sorted;

    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    for (NSDictionary *a in apps) [ids addObject:a[@"id"]];
    self.appBundleIds = ids;

    NSMutableArray *specs = [NSMutableArray array];

    if (apps.count == 0) {
        // 空状态：给出解释 + 重试入口，而不是一片空白
        [specs addObject:[PSSpecifier groupSpecifierWithName:
            @"未能枚举到任何已安装应用。可能是当前越狱环境限制了设置进程的权限。"]];

        PSSpecifier *retry = [PSSpecifier preferenceSpecifierNamed:@"重新加载应用列表"
                                                            target:self
                                                               set:NULL
                                                               get:NULL
                                                            detail:nil
                                                              cell:PSButtonCell
                                                              edit:nil];
        FTApplyButtonAction(retry, @selector(reloadAppSpecifiers));
        [retry setProperty:@"ft_action_reload" forKey:@"key"];
        [specs addObject:retry];

        PSSpecifier *tip = [PSSpecifier groupSpecifierWithName:
            @"提示：也可以下拉通知中心点击「注销」（ldrestart）后重新打开设置再试；或从「批量」菜单里选「重新加载应用列表」。"];
        [specs addObject:tip];

        self.allSpecifiers = specs;
        [self setSpecifiers:specs];
        [self ft_reloadTable];
        return;
    }

    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:
        [NSString stringWithFormat:@"已安装应用（%lu）\n开关打开 = 插件在此 App 生效，关闭 = 不生效。默认全部开启。",
         (unsigned long)apps.count]];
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
        if (!icon) icon = [self fallbackIconForBundleID:bid];
        if (icon) [spec setProperty:icon forKey:@"iconImage"];
        [specs addObject:spec];
    }

    self.allSpecifiers = specs;
    [self setSpecifiers:specs];
    [self ft_reloadTable];
}

// workspace 枚举没有图标时的备用图标（容器扫描路径已尽量取过一次）
- (UIImage *)fallbackIconForBundleID:(NSString *)bid {
    if (!bid.length) return nil;
    @try {
        SEL iconSEL = @selector(_applicationIconImageForBundleIdentifier:format:scale:);
        if ([[UIImage class] respondsToSelector:iconSEL]) {
            return ((UIImage *(*)(id, SEL, NSString *, NSInteger, CGFloat))objc_msgSend)
                ([UIImage class], iconSEL, bid, 0, [UIScreen mainScreen].scale);
        }
    } @catch (NSException *e) {}
    return nil;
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
        if ([name isEqualToString:@"enableAllApps"])  { [self enableAllApps]; return; }
        if ([name isEqualToString:@"disableAllApps"]) { [self disableAllApps]; return; }
        if ([name isEqualToString:@"reloadAppSpecifiers"]) { [self reloadAppSpecifiers]; return; }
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
    if ([name isKindOfClass:[NSString class]]) {
        if ([name isEqualToString:@"enableAllApps"])  { [self enableAllApps];  [tableView deselectRowAtIndexPath:indexPath animated:YES]; return; }
        if ([name isEqualToString:@"disableAllApps"]) { [self disableAllApps]; [tableView deselectRowAtIndexPath:indexPath animated:YES]; return; }
        if ([name isEqualToString:@"reloadAppSpecifiers"]) { [self reloadAppSpecifiers]; [tableView deselectRowAtIndexPath:indexPath animated:YES]; return; }
    }

    struct objc_super su = { self, [PSListController class] };
    if ([PSListController instancesRespondToSelector:_cmd]) {
        ((void (*)(struct objc_super *, SEL, id, id))objc_msgSendSuper)(&su, _cmd, tableView, indexPath);
    }
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
}

- (void)enableAllApps  { [self setAllApps:YES];  }
- (void)disableAllApps { [self setAllApps:NO]; }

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

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *q = searchController.searchBar.text ?: @"";
    if (q.length == 0) {
        [self setSpecifiers:self.allSpecifiers];
        [self ft_reloadTable];
        return;
    }
    NSString *query = q.lowercaseString;
    NSMutableArray *filtered = [NSMutableArray array];
    for (PSSpecifier *spec in self.allSpecifiers) {
        // 保留分组标题（过滤模式下显示一条计数说明）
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
        // 跳过按钮 cell（一键全开/全关/重试），搜索结果只保留 App 开关
        id cellType = [spec propertyForKey:@"cell"];
        if ([cellType isKindOfClass:[NSString class]] &&
            [cellType isEqualToString:@"PSButtonCell"]) continue;

        NSString *bid = [[spec propertyForKey:@"key"] lowercaseString] ?: @"";
        NSString *name = [spec.name lowercaseString] ?: @"";
        if ([name containsString:query] || [bid containsString:query]) {
            [filtered addObject:spec];
        }
    }
    [self setSpecifiers:filtered];
    [self ft_reloadTable];
}

@end
