#import "FTRootListController.h"
#import <Preferences/PSListController.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdlib.h>
#import <dirent.h>

static NSString *const kPrefsDomain = @"cn.ft.navtranslate";
static NSString *const kAppStatesKey = @"应用启用状态";

static NSString *FTJBRootPrefix(void) {
    const char *p = getenv("JBROOT");
    if (p && strlen(p)) return [NSString stringWithUTF8String:p];
    return @"";
}

@interface LSApplicationWorkspace : NSObject
+ (instancetype)defaultWorkspace;
@end

#pragma mark - 应用枚举（三条策略，与原列表页一致）

// 后台服务过滤：Internal 应用类型 / 名字带 daemon、xpc 的都不显示
static BOOL FTIsBackgroundService(NSString *bundleId) {
    if (!bundleId.length) return YES;
    NSString *lb = bundleId.lowercaseString;
    return [lb containsString:@"daemon"] || [lb containsString:@"xpc"];
}

static NSArray<NSDictionary<NSString *, id> *> *FTEnumAppsViaWorkspace(NSMutableArray<NSString *> *diag) {
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray array];
    @try {
        Class WSClass = objc_getClass("LSApplicationWorkspace");
        if (!WSClass) { if (diag) [diag addObject:@"① LSApplicationWorkspace：类不存在"]; return out; }
        id workspace = [WSClass respondsToSelector:@selector(defaultWorkspace)]
                           ? [WSClass defaultWorkspace] : nil;
        if (!workspace) { if (diag) [diag addObject:@"① defaultWorkspace：为 nil"]; return out; }
        for (NSString *selName in @[@"allApplications", @"installedApplications", @"availableApplications"]) {
            SEL sel = NSSelectorFromString(selName);
            if (![workspace respondsToSelector:sel]) continue;
            NSArray *proxies = ((NSArray *(*)(id, SEL))objc_msgSend)(workspace, sel);
            for (id p in proxies) {
                NSString *bid = nil, *name = nil;
                @try { bid = [p valueForKey:@"applicationIdentifier"]; } @catch (NSException *e) {}
                if (!bid.length) @try { bid = [p valueForKey:@"bundleIdentifier"]; } @catch (NSException *e) {}
                if (FTIsBackgroundService(bid)) continue;
                // applicationType: User=用户 App / System=系统 App / Internal=后台服务（不显示）
                NSString *type = nil;
                @try { type = [p valueForKey:@"applicationType"]; } @catch (NSException *e) {}
                if (type && [type isEqualToString:@"Internal"]) continue;
                @try { name = [p valueForKey:@"localizedName"]; } @catch (NSException *e) {}
                if (!name.length) @try { name = [p valueForKey:@"bundleDisplayName"]; } @catch (NSException *e) {}
                if (!bid.length) continue;
                [out addObject:@{@"id": bid, @"name": name.length ? name : bid}];
            }
            if (diag) [diag addObject:[NSString stringWithFormat:@"① workspace.%@：%lu 条", selName, (unsigned long)out.count]];
            if (out.count) break;
        }
    } @catch (NSException *e) {}
    return out;
}

static NSArray<NSDictionary<NSString *, id> *> *FTEnumAppsViaFilesystem(NSMutableArray<NSString *> *diag) {
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSFileManager *fm = [NSFileManager defaultManager];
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
    for (NSString *root in roots) {
        NSArray *uuids = [fm contentsOfDirectoryAtPath:root error:nil];
        unsigned long found = 0;
        for (NSString *u in uuids) {
            NSString *dir = [root stringByAppendingPathComponent:u];
            NSArray *entries = [fm contentsOfDirectoryAtPath:dir error:nil];
            for (NSString *entry in entries) {
                if (![entry hasSuffix:@".app"]) continue;
                found++;
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
                                      [[dir stringByAppendingPathComponent:entry]
                                       stringByAppendingPathComponent:@"Info.plist"]];
                if (![info isKindOfClass:[NSDictionary class]]) continue;
                NSString *bid = info[@"CFBundleIdentifier"];
                if (!bid.length) continue;
                if (FTIsBackgroundService(bid)) continue;
                // 系统 App 只保留用户可见的（有图标配置）；后台服务/守护进程无图标配置
                if ([bid hasPrefix:@"com.apple."] && !info[@"CFBundleIcons"]) continue;
                if ([info objectForKey:@"NSExtension"]) continue;
                if ([seen containsObject:bid]) continue;
                NSString *name = info[@"CFBundleDisplayName"];
                if (![name isKindOfClass:[NSString class]] || !name.length)
                    name = info[@"CFBundleName"];
                if (![name isKindOfClass:[NSString class]] || !name.length) name = bid;
                [out addObject:@{@"id": bid, @"name": name}];
                [seen addObject:bid];
            }
        }
        if (diag) [diag addObject:[NSString stringWithFormat:@"② %@ 目录:%lu .app:%lu",
                                   root, (unsigned long)uuids.count, found]];
    }
    return out;
}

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
    for (NSString *root in roots) {
        DIR *d = opendir(root.fileSystemRepresentation);
        if (!d) {
            if (diag) [diag addObject:[NSString stringWithFormat:@"③ opendir %@ errno=%d", root, errno]];
            continue;
        }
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
                NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
                                      [[dir stringByAppendingPathComponent:entry]
                                       stringByAppendingPathComponent:@"Info.plist"]];
                if (![info isKindOfClass:[NSDictionary class]]) continue;
                NSString *bid = info[@"CFBundleIdentifier"];
                if (!bid.length) continue;
                if (FTIsBackgroundService(bid)) continue;
                if ([bid hasPrefix:@"com.apple."] && !info[@"CFBundleIcons"]) continue;
                if ([info objectForKey:@"NSExtension"]) continue;
                if ([seen containsObject:bid]) continue;
                NSString *name = info[@"CFBundleDisplayName"];
                if (![name isKindOfClass:[NSString class]] || !name.length)
                    name = info[@"CFBundleName"];
                if (![name isKindOfClass:[NSString class]] || !name.length) name = bid;
                [out addObject:@{@"id": bid, @"name": name}];
                [seen addObject:bid];
            }
            closedir(d2);
        }
        closedir(d);
    }
    return out;
}

#pragma mark - 控制器

@interface FTRootListController () <UISearchBarDelegate>
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, id> *> *apps;
@property (nonatomic, strong) NSArray<NSString *> *appBundleIds;
@property (nonatomic, strong) UISearchBar *searchBar;
@property (nonatomic, strong) NSArray *baseSpecifiers;   // plist 定义的固定项
@property (nonatomic, strong) NSArray *appGroupSpec;     // 「生效应用」分组头
@property (nonatomic, strong) NSArray *allAppSpecifiers; // 全部 App 开关 specifier
@property (nonatomic, strong) NSString *currentQuery;
@property (nonatomic, strong) NSMutableArray *ftSpecifiers;  // 我们自己那份 specifier 列表
- (void)applySearchFilter;
- (void)ft_reloadTable;
- (void)ft_syncSpecifiersToSuper;
- (UITableView *)ft_tableView;
- (void)rebuildSpecifiers;
@end

@implementation FTRootListController

- (NSDictionary *)loadStates {
    CFStringRef domain = (__bridge CFStringRef)kPrefsDomain;
    CFPropertyListRef raw = CFPreferencesCopyAppValue((__bridge CFStringRef)kAppStatesKey, domain);
    NSDictionary *d = (__bridge_transfer NSDictionary *)raw;
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
}

- (void)saveStates:(NSDictionary *)states {
    CFStringRef domain = (__bridge CFStringRef)kPrefsDomain;
    CFPreferencesSetAppValue((__bridge CFStringRef)kAppStatesKey,
                             (__bridge CFPropertyListRef)states, domain);
    CFPreferencesAppSynchronize(domain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                          CFSTR("cn.ft.navtranslate.changed"),
                                          NULL, NULL, true);
}

// 注意：不要直接读写 _specifiers。仓库自带的 Preferences 头把 PSListController
// 声明成 UITableViewController 的子类，真机上它其实是 PSViewController 的子类，
// 直接用 ivar 会用错偏移量（写的值 libprefs 根本看不到）。
// 所以自己存一份（ftSpecifiers），再用 KVC 把结果交给 libprefs（运行期按真实
// 偏移找 setSpecifiers: / _specifiers）。
- (NSArray *)specifiers {
    if (!self.ftSpecifiers) {
        NSArray *base = [self loadSpecifiersFromPlistName:@"Root" target:self];
        self.ftSpecifiers = [[self specifiersByAppendingAppSwitches:base] mutableCopy];
        [self ft_syncSpecifiersToSuper];
    }
    return self.ftSpecifiers;
}

- (void)ft_syncSpecifiersToSuper {
    @try {
        [self setValue:[self.ftSpecifiers copy] forKey:@"specifiers"];
    } @catch (NSException *e) {
    }
}

// 在 plist specifier 末尾追加：生效应用分组 + 每个 App 一个开关
- (NSArray *)specifiersByAppendingAppSwitches:(NSArray *)base {
    NSMutableArray<NSString *> *diag = [NSMutableArray array];
    NSArray<NSDictionary<NSString *, id> *> *apps = FTEnumAppsViaWorkspace(diag);
    if (apps.count == 0) apps = FTEnumAppsViaFilesystem(diag);
    if (apps.count == 0) apps = FTEnumAppsViaDirent(diag);

    NSMutableArray *sorted = [apps mutableCopy];
    [sorted sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] compare:b[@"name"] options:NSCaseInsensitiveSearch];
    }];
    self.apps = sorted;
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    for (NSDictionary *a in sorted) [ids addObject:a[@"id"]];
    self.appBundleIds = ids;

    self.baseSpecifiers = base;
    NSMutableArray *specs = [NSMutableArray array];

    if (sorted.count == 0) {
        PSSpecifier *g = [PSSpecifier groupSpecifierWithName:
            [NSString stringWithFormat:@"生效应用：未能枚举到应用列表。\n%@", [diag componentsJoinedByString:@"\n"]]];
        self.appGroupSpec = @[g];
        self.allAppSpecifiers = @[];
        [specs addObjectsFromArray:base];
        [specs addObjectsFromArray:self.appGroupSpec];
        return specs;
    }

    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:
        [NSString stringWithFormat:@"生效应用（%lu）· 开=生效 关=不生效 · 仅勾选生效",
         (unsigned long)sorted.count]];
    self.appGroupSpec = @[group];

    NSMutableArray *appSpecs = [NSMutableArray array];
    BOOL defaultOn = ([self loadStates].count == 0);
    for (NSDictionary *app in sorted) {
        PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:app[@"name"]
                                                           target:self
                                                              set:@selector(setPreferenceValue:specifier:)
                                                              get:@selector(readPreferenceValue:)
                                                           detail:nil
                                                             cell:PSSwitchCell
                                                             edit:nil];
        [spec setProperty:app[@"id"] forKey:@"key"];
        [spec setProperty:@(defaultOn) forKey:@"default"];
        [spec setProperty:@YES forKey:@"ftAppSwitch"];
        [appSpecs addObject:spec];
    }
    self.allAppSpecifiers = appSpecs;

    [specs addObjectsFromArray:base];
    [specs addObjectsFromArray:self.appGroupSpec];
    [specs addObjectsFromArray:appSpecs];
    return specs;
}

// 搜索：只保留名称或 Bundle ID 匹配的 App 开关行
- (void)applySearchFilter {
    NSString *q = (self.currentQuery ?: @"").lowercaseString;
    NSMutableArray *specs = [NSMutableArray array];
    [specs addObjectsFromArray:self.baseSpecifiers ?: @[]];
    if (q.length == 0) {
        [specs addObjectsFromArray:self.appGroupSpec ?: @[]];
        [specs addObjectsFromArray:self.allAppSpecifiers ?: @[]];
    } else {
        NSMutableArray *f = [NSMutableArray array];
        for (PSSpecifier *spec in self.allAppSpecifiers) {
            NSString *n = ([spec.name lowercaseString] ?: @"");
            NSString *b = ([[spec propertyForKey:@"key"] lowercaseString] ?: @"");
            if ([n containsString:q] || [b containsString:q]) [f addObject:spec];
        }
        PSSpecifier *g = [PSSpecifier groupSpecifierWithName:
            [NSString stringWithFormat:@"搜索结果（%lu）", (unsigned long)f.count]];
        [specs addObject:g];
        [specs addObjectsFromArray:f];
    }
    self.ftSpecifiers = [specs mutableCopy];
    [self ft_syncSpecifiersToSuper];
    [self ft_reloadTable];
}

// 只刷新表格数据，不走 libprefs 的 reloadSpecifiers：
// 后者会按 Root.plist 重新生成一遍 specifier，把这里过滤好的数组整个换掉，
// 于是搜索框无论输入什么都看不到变化（v2.7.0 的搜索就是这样失效的）。
// 取 libprefs 的表格视图（真机类不一定实现 -tableView，逐个办法试）
- (UITableView *)ft_tableView {
    for (NSString *name in @[@"tableView", @"table"]) {
        SEL sel = NSSelectorFromString(name);
        if (![self respondsToSelector:sel]) continue;
        id t = ((id (*)(id, SEL))objc_msgSend)(self, sel);
        if ([t isKindOfClass:[UITableView class]]) return t;
    }
    for (NSString *key in @[@"tableView", @"table", @"_tableView", @"_table"]) {
        @try {
            id t = [self valueForKey:key];
            if ([t isKindOfClass:[UITableView class]]) return t;
        } @catch (NSException *e) { }
    }
    return nil;
}

- (void)ft_reloadTable {
    UITableView *tv = [self ft_tableView];
    if (!tv) {
        // 实在找不到表格：退回父类实现（至少不会崩）
        [self reloadSpecifiers];
        return;
    }
    // libprefs 重新加载时会把表格头换掉，这里顺手把搜索框放回去
    if (self.searchBar && tv.tableHeaderView != self.searchBar) {
        self.searchBar.frame = CGRectMake(0, 0, tv.bounds.size.width, 44.0);
        tv.tableHeaderView = self.searchBar;
    }
    [tv reloadData];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"FT 翻译导航 Pro";
    [self buildBatchBarButton];
    [self setupSearchBar];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(ft_didBecomeActive:)
                                                 name:UIApplicationDidBecomeActiveNotification
                                               object:nil];
}

- (void)ft_didBecomeActive:(NSNotification *)note {
    (void)[self specifiers];
    [self ft_syncSpecifiersToSuper];
    [self ft_reloadTable];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

// 自建 UISearchBar：不依赖 UISearchController 的 presentation 机制
// （libprefs 容器里其 resultsUpdater 回调不可靠），直接用 searchBarDelegate。
- (void)setupSearchBar {
    UISearchBar *sb = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, 0, 44.0)];
    sb.placeholder = @"搜索应用名称或 Bundle ID";
    sb.delegate = self;
    sb.showsCancelButton = YES;
    sb.returnKeyType = UIReturnKeySearch;
    sb.autocorrectionType = UITextAutocorrectionTypeNo;
    sb.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchBar = sb;

    // 首选：挂在 libprefs 管理的表格头部；取不到则退回导航标题位
    UITableView *tv = [self ft_tableView];

    if (tv) {
        sb.frame = CGRectMake(0, 0, tv.bounds.size.width ?: self.view.bounds.size.width, 44.0);
        sb.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        tv.tableHeaderView = sb;
    } else {
        self.navigationItem.titleView = sb;
    }
}

#pragma mark - UISearchBarDelegate

- (void)searchBar:(UISearchBar *)searchBar textDidChange:(NSString *)searchText {
    // 搜索框可能在 specifier 还没生成时就能输入，这里保证有一份全量数据
    if (!self.allAppSpecifiers) {
        (void)[self specifiers];
    }
    self.currentQuery = searchText ?: @"";
    [self applySearchFilter];
}

- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar {
    [searchBar resignFirstResponder];
}

- (void)searchBarCancelButtonClicked:(UISearchBar *)searchBar {
    searchBar.text = @"";
    self.currentQuery = @"";
    [self applySearchFilter];
    [searchBar resignFirstResponder];
}

// 导航栏「批量」菜单：全开 / 全关 / 重新加载
- (void)buildBatchBarButton {
    if (@available(iOS 14.0, *)) {
        __weak typeof(self) weakSelf = self;
        UIAction *on = [UIAction actionWithTitle:@"全部开启"
                                          image:[UIImage systemImageNamed:@"checkmark.circle"]
                                     identifier:nil handler:^(__kindof UIAction *a) {
            [weakSelf setAllEnabled:YES];
        }];
        UIAction *off = [UIAction actionWithTitle:@"全部关闭"
                                          image:[UIImage systemImageNamed:@"xmark.circle"]
                                     identifier:nil handler:^(__kindof UIAction *a) {
            [weakSelf setAllEnabled:NO];
        }];
        UIAction *reload = [UIAction actionWithTitle:@"重新加载应用列表"
                                              image:[UIImage systemImageNamed:@"arrow.clockwise"]
                                         identifier:nil handler:^(__kindof UIAction *a) {
            [weakSelf rebuildSpecifiers];
        }];
        UIMenu *menu = [UIMenu menuWithTitle:@"批量设置" children:@[on, off, reload]];
        UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithTitle:@"批量"
                                                                 style:UIBarButtonItemStylePlain
                                                                target:nil action:nil];
        item.menu = menu;
        self.navigationItem.rightBarButtonItem = item;
    }
}

- (void)rebuildSpecifiers {
    self.baseSpecifiers = nil;
    self.appGroupSpec = nil;
    self.allAppSpecifiers = nil;
    self.ftSpecifiers = nil;
    (void)[self specifiers];      // 重新枚举应用并生成 specifier
    if (self.currentQuery.length) {
        [self applySearchFilter];
    } else {
        [self ft_reloadTable];
    }
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // 首次进入时生成并同步一份 specifier（开关状态也可能被外部改动）
    (void)[self specifiers];
    [self ft_syncSpecifiersToSuper];
    if (self.currentQuery.length) {
        [self applySearchFilter];
    } else {
        [self ft_reloadTable];
    }
}

- (void)setAllEnabled:(BOOL)enabled {
    NSMutableDictionary *states = [[self loadStates] mutableCopy] ?: [NSMutableDictionary dictionary];
    for (NSString *bid in self.appBundleIds) states[bid] = @(enabled);
    [self saveStates:states];
    [self rebuildSpecifiers];
}

#pragma mark - App 开关读写（仅拦截 ftAppSwitch，其余走父类默认逻辑）

- (id)readPreferenceValue:(PSSpecifier *)specifier {
    if ([[specifier propertyForKey:@"ftAppSwitch"] boolValue]) {
        NSDictionary *states = [self loadStates];
        id v = states[[specifier propertyForKey:@"key"]];
        if (!v) return @(states.count == 0); // 空表=默认全开；已配置则未勾选为关
        if ([v isKindOfClass:[NSNumber class]]) return v;
        if ([v isKindOfClass:[NSString class]]) return @([v boolValue]);
        return @(states.count == 0);
    }
    return [super readPreferenceValue:specifier];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    if ([[specifier propertyForKey:@"ftAppSwitch"] boolValue]) {
        NSString *bid = [specifier propertyForKey:@"key"];
        if (!bid.length) return;
        NSMutableDictionary *states = [[self loadStates] mutableCopy] ?: [NSMutableDictionary dictionary];
        states[bid] = @([value boolValue]);
        [self saveStates:states];
        return;
    }
    struct objc_super su = { self, [PSListController class] };
    ((void (*)(struct objc_super *, SEL, id, id))objc_msgSendSuper)(&su, @selector(setPreferenceValue:specifier:), value, specifier);
}

@end
