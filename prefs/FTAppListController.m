#import "FTAppListController.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdlib.h>
#import <dirent.h>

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
// roothide 下 allApplications 常返回空，这里多探测几个候选 selector，一个不成就换下一个。
static NSArray<NSDictionary<NSString *, id> *> *FTEnumAppsViaWorkspace(NSMutableArray<NSString *> *diag) {
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray array];
    @try {
        Class WSClass = objc_getClass("LSApplicationWorkspace");
        if (!WSClass) { if (diag) [diag addObject:@"① LSApplicationWorkspace：类不存在"]; return out; }
        id workspace = [WSClass respondsToSelector:@selector(defaultWorkspace)]
                           ? [WSClass defaultWorkspace] : nil;
        if (!workspace) { if (diag) [diag addObject:@"① defaultWorkspace：为 nil"]; return out; }

        NSArray *selNames = @[@"allApplications", @"installedApplications", @"availableApplications"];
        for (NSString *selName in selNames) {
            SEL sel = NSSelectorFromString(selName);
            if (![workspace respondsToSelector:sel]) {
                if (diag) [diag addObject:[NSString stringWithFormat:@"① workspace 不支持 %@", selName]];
                continue;
            }
            NSArray *proxies = ((NSArray *(*)(id, SEL))objc_msgSend)(workspace, sel);
            for (id p in proxies) {
                NSString *bid = nil, *name = nil;
                @try { bid = [p valueForKey:@"applicationIdentifier"]; } @catch (NSException *e) {}
                if (!bid.length) @try { bid = [p valueForKey:@"bundleIdentifier"]; } @catch (NSException *e) {}
                @try { name = [p valueForKey:@"localizedName"]; } @catch (NSException *e) {}
                if (!name.length) @try { name = [p valueForKey:@"bundleDisplayName"]; } @catch (NSException *e) {}
                if (!bid.length) continue;
                if (!name.length) name = bid;
                [out addObject:@{@"id": bid, @"name": name}];
            }
            if (diag) [diag addObject:[NSString stringWithFormat:@"① workspace.%@：%lu 条", selName, (unsigned long)out.count]];
            if (out.count) break;
        }
    } @catch (NSException *e) {
        if (diag) [diag addObject:[NSString stringWithFormat:@"① workspace 异常：%@", e.reason ?: e.name]];
    }
    return out;
}

// 策略 2：直接扫描 App 包容器目录读 Info.plist。
// diag 输出每条候选路径的存在性与可枚举情况，空列表时显示给用户定位问题。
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

static NSArray<NSDictionary<NSString *, id> *> *FTEnumAppsViaFilesystem(NSMutableArray<NSString *> *diag) {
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

    unsigned long totalApps = 0;
    for (NSString *root in roots) {
        BOOL isDir = NO;
        BOOL exists = [fm fileExistsAtPath:root isDirectory:&isDir];
        NSArray *uuids = [fm contentsOfDirectoryAtPath:root error:nil];
        unsigned long found = 0;
        if (uuids.count) {
            for (NSString *u in uuids) {
                NSString *dir = [root stringByAppendingPathComponent:u];
                NSArray *entries = [fm contentsOfDirectoryAtPath:dir error:nil];
                for (NSString *entry in entries) {
                    if (![entry hasSuffix:@".app"]) continue;
                    found++;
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
        totalApps += found;
        if (diag) {
            [diag addObject:[NSString stringWithFormat:@"② %@ 存在:%@ 目录:%lu .app:%lu",
                             root,
                             exists ? (isDir ? @"是" : @"文件") : @"否",
                             (unsigned long)uuids.count, found]];
        }
    }
    if (diag) [diag addObject:[NSString stringWithFormat:@"② 文件扫描合计：找到 %lu 个 .app，收录 %lu 个第三方",
                               totalApps, (unsigned long)out.count]];
    return out;
}

// 策略 3：C 级 opendir/readdir 扫描（绕开 NSFileManager，万一它被什么东西拦了）
static NSArray<NSDictionary<NSString *, id> *> *FTEnumAppsViaDirent(NSMutableArray<NSString *> *diag) {
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    NSString *jb = FTJBRootPrefix();
    NSMutableArray<NSString *> *roots = [NSMutableArray array];
    for (NSString *r in @[@"/var/containers/Bundle/Application",
                          @"/private/var/containers/Bundle/Application",
                          @"/var/mobile/Containers/Bundle/Application",
                          @"/var/jb/var/containers/Bundle/Application",
                          @"/var/jb/var/mobile/Containers/Bundle/Application"]) {
        [roots addObject:r];
        if (jb.length) [roots addObject:[jb stringByAppendingString:r]];
    }

    unsigned long totalApps = 0;
    for (NSString *root in roots) {
        DIR *d = opendir(root.fileSystemRepresentation);
        if (!d) {
            if (diag) [diag addObject:[NSString stringWithFormat:@"③ opendir %@ 失败 errno=%d", root, errno]];
            continue;
        }
        unsigned long found = 0;
        struct dirent *de;
        while ((de = readdir(d)) != NULL) {
            NSString *u = [NSString stringWithUTF8String:de->d_name];
            if (u.length <= 2 || [u hasPrefix:@"."]) continue;
            NSString *dir = [root stringByAppendingPathComponent:u];
            DIR *d2 = opendir(dir.fileSystemRepresentation);
            if (!d2) continue;
            struct dirent *de2;
            while ((de2 = readdir(d2)) != NULL) {
                NSString *entry = [NSString stringWithUTF8String:de2->d_name];
                if (![entry hasSuffix:@".app"]) continue;
                found++;
                NSString *appPath = [dir stringByAppendingPathComponent:entry];
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
                                      [appPath stringByAppendingPathComponent:@"Info.plist"]];
                if (![info isKindOfClass:[NSDictionary class]]) continue;
                NSString *bid = info[@"CFBundleIdentifier"];
                if (!bid.length || [bid hasPrefix:@"com.apple."]) continue;
                if ([info objectForKey:@"NSExtension"]) continue;
                if ([seen containsObject:bid]) continue;

                NSString *name = info[@"CFBundleDisplayName"];
                if (![name isKindOfClass:[NSString class]] || !name.length)
                    name = info[@"CFBundleName"];
                if (![name isKindOfClass:[NSString class]] || !name.length) name = bid;
                UIImage *icon = FTIconFromAppDir(appPath, info);
                [out addObject:@{@"id": bid, @"name": name, @"icon": icon ?: [NSNull null]}];
                [seen addObject:bid];
            }
            closedir(d2);
        }
        closedir(d);
        totalApps += found;
        if (diag) [diag addObject:[NSString stringWithFormat:@"③ opendir %@ 成功，.app:%lu", root, found]];
    }
    if (diag) [diag addObject:[NSString stringWithFormat:@"③ dirent 扫描合计：找到 %lu 个 .app，收录 %lu 个第三方",
                               totalApps, (unsigned long)out.count]];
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

    // 逐级尝试三条策略，诊断信息实时记录，枚举失败时直接显示在页面上
    NSMutableArray<NSString *> *diag = [NSMutableArray array];
    NSArray<NSDictionary<NSString *, id> *> *apps = FTEnumAppsViaWorkspace(diag);
    if (apps.count == 0) apps = FTEnumAppsViaFilesystem(diag);
    if (apps.count == 0) apps = FTEnumAppsViaDirent(diag);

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
        // 空状态：三条策略的诊断详情直接显示出来，用户截图即可定位
        NSString *diagText = [diag componentsJoinedByString:@"\n"];
        [specs addObject:[PSSpecifier groupSpecifierWithName:
            [NSString stringWithFormat:@"未能枚举到任何已安装应用。诊断信息：\n%@", diagText]]];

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
