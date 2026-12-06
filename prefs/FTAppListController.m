#import "FTAppListController.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <stdlib.h>
#import <dirent.h>

static NSString *const kAppStatesKey = @"应用启用状态";
static NSString *const kPrefsDomain = @"cn.ft.navtranslate";

// roothide 环境下，jbroot 前缀通过环境变量注入
static NSString *FTJBRootPrefix(void) {
    const char *p = getenv("JBROOT");
    if (p && strlen(p)) return [NSString stringWithUTF8String:p];
    return @"";
}

@interface UIImage (FTPrivate)
+ (UIImage *)_applicationIconImageForBundleIdentifier:(NSString *)bundleIdentifier
                                               format:(NSInteger)format
                                                scale:(CGFloat)scale;
@end

@interface LSApplicationWorkspace : NSObject
+ (instancetype)defaultWorkspace;
@end

#pragma mark - 应用枚举（三条策略）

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

// 策略 1：LSApplicationWorkspace 多 selector 探测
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
            if (![workspace respondsToSelector:sel]) {
                if (diag) [diag addObject:[NSString stringWithFormat:@"① 不支持 %@", selName]];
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
        if (diag) [diag addObject:[NSString stringWithFormat:@"① 异常：%@", e.reason ?: e.name]];
    }
    return out;
}

// 策略 2：NSFileManager 扫描 App 包容器目录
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

    unsigned long totalApps = 0;
    for (NSString *root in roots) {
        BOOL isDir = NO;
        BOOL exists = [fm fileExistsAtPath:root isDirectory:&isDir];
        NSArray *uuids = [fm contentsOfDirectoryAtPath:root error:nil];
        unsigned long found = 0;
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
        }
        totalApps += found;
        if (diag) [diag addObject:[NSString stringWithFormat:@"② %@ 存在:%@ 目录:%lu .app:%lu",
                                   root, exists ? @"是" : @"否",
                                   (unsigned long)uuids.count, found]];
    }
    if (diag) [diag addObject:[NSString stringWithFormat:@"② 文件扫描合计：.app %lu 个，收录第三方 %lu 个",
                               totalApps, (unsigned long)out.count]];
    return out;
}

// 策略 3：C 级 opendir/readdir 扫描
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
            if (diag) [diag addObject:[NSString stringWithFormat:@"③ opendir %@ errno=%d", root, errno]];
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
        if (diag) [diag addObject:[NSString stringWithFormat:@"③ opendir %@ 成功 .app:%lu", root, found]];
    }
    if (diag) [diag addObject:[NSString stringWithFormat:@"③ dirent 扫描合计：.app %lu 个，收录第三方 %lu 个",
                               totalApps, (unsigned long)out.count]];
    return out;
}

#pragma mark - 控制器（完全自绘，不依赖 libprefs 渲染）

@interface FTAppListController () <UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating>
@property (nonatomic, strong) UITableView *ftTable;          // 自建表格，避开 PSListController 的 tableView
@property (nonatomic, strong) UIView *emptyView;             // 空状态/诊断视图
@property (nonatomic, strong) UITextView *diagTextView;
@property (nonatomic, strong) UILabel *emptyTitleLabel;
@property (nonatomic, strong) UIButton *retryButton;
@property (nonatomic, strong) UILabel *tipLabel;
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, id> *> *allApps;   // 全量
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, id> *> *visibleApps; // 搜索过滤后
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *states;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, strong) UILabel *countLabel;           // 导航栏下的计数说明
@end

@implementation FTAppListController

// 明确告知 libprefs 本控制器对应的 plist（非空 specifier 数组，
// 避免其内部数据源在 specifier 数组为空时越界崩溃 / failed to load plist 警告）
- (NSString *)plistName {
    return @"FTAppListController";
}

// 移除 libprefs 自建的 specifier 表格：它会拦截点击事件（controllerForSpecifier:），
// 我们的自绘表格必须独占本页视图。
- (void)ft_removeNativeTables {
    for (UIView *v in [self.view.subviews copy]) {
        if ([v isKindOfClass:[UITableView class]] && v != self.ftTable) [v removeFromSuperview];
    }
}

- (NSDictionary *)loadStates {
    CFStringRef domain = (__bridge CFStringRef)kPrefsDomain;
    CFPropertyListRef raw = CFPreferencesCopyAppValue((__bridge CFStringRef)kAppStatesKey, domain);
    NSDictionary *d = (__bridge_transfer NSDictionary *)raw;
    if (![d isKindOfClass:[NSDictionary class]]) d = @{};
    return [NSMutableDictionary dictionaryWithDictionary:d];
}

- (void)saveStates {
    CFStringRef domain = (__bridge CFStringRef)kPrefsDomain;
    CFPreferencesSetAppValue((__bridge CFStringRef)kAppStatesKey,
                             (__bridge CFPropertyListRef)self.states, domain);
    CFPreferencesAppSynchronize(domain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                          CFSTR("cn.ft.navtranslate.changed"),
                                          NULL, NULL, true);
}

- (BOOL)isEnabledFor:(NSString *)bid {
    NSNumber *v = self.states[bid];
    return v ? v.boolValue : YES; // 默认开启
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"应用开关";
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    [self ft_removeNativeTables];

    _states = [[self loadStates] mutableCopy] ?: [NSMutableDictionary dictionary];
    _allApps = @[];
    _visibleApps = @[];

    // 计数说明条
    UILabel *cl = [[UILabel alloc] initWithFrame:CGRectMake(0, 0, 0, 30)];
    cl.font = [UIFont systemFontOfSize:13];
    cl.textColor = [UIColor secondaryLabelColor];
    cl.textAlignment = NSTextAlignmentCenter;
    cl.numberOfLines = 1;
    cl.text = @"";
    self.countLabel = cl;

    // 自建表格（insetGrouped 即 iOS 17 原生风格）
    UITableView *tv = [[UITableView alloc] initWithFrame:self.view.bounds
                                                   style:UITableViewStyleInsetGrouped];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.dataSource = self;
    tv.delegate = self;
    tv.rowHeight = 52.0;
    tv.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    self.ftTable = tv;
    [self.view addSubview:tv];

    // 空状态视图（诊断信息 + 重试按钮）
    [self buildEmptyView];

    // iOS 17 风格：搜索框收进导航栏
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

    [self buildBatchBarButton];
    [self reloadApps];
}

- (void)buildEmptyView {
    UILabel *title = [[UILabel alloc] init];
    title.text = @"未能枚举到任何已安装应用";
    title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    title.textAlignment = NSTextAlignmentCenter;
    title.textColor = [UIColor labelColor];

    UITextView *diag = [[UITextView alloc] init];
    diag.editable = NO;
    diag.scrollEnabled = YES;
    diag.font = [UIFont fontWithName:@"Menlo" size:10.5] ?: [UIFont systemFontOfSize:10.5];
    diag.backgroundColor = [UIColor secondarySystemBackgroundColor];
    diag.layer.cornerRadius = 10.0;
    diag.textAlignment = NSTextAlignmentLeft;

    UIButton *retry = [UIButton buttonWithType:UIButtonTypeSystem];
    [retry setTitle:@"重新加载应用列表" forState:UIControlStateNormal];
    retry.titleLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    [retry addTarget:self action:@selector(reloadApps) forControlEvents:UIControlEventTouchUpInside];
    retry.layer.cornerRadius = 12.0;
    retry.backgroundColor = [UIColor systemBlueColor];
    [retry setTitleColor:[UIColor whiteColor] forState:UIControlStateNormal];

    UILabel *tip = [[UILabel alloc] init];
    tip.text = @"下方诊断信息请截图发给开发者";
    tip.font = [UIFont systemFontOfSize:12];
    tip.textColor = [UIColor secondaryLabelColor];
    tip.textAlignment = NSTextAlignmentCenter;

    UIView *container = [[UIView alloc] init];
    container.hidden = YES;
    container.backgroundColor = [UIColor systemBackgroundColor];
    self.emptyTitleLabel = title;
    self.diagTextView = diag;
    self.retryButton = retry;
    self.tipLabel = tip;
    [container addSubview:title];
    [container addSubview:diag];
    [container addSubview:retry];
    [container addSubview:tip];
    self.emptyView = container;
    [self.view addSubview:container];
}

- (void)layoutEmptyView {
    UIView *c = self.emptyView;
    if (!c) return;
    CGFloat w = self.view.bounds.size.width - 32.0;
    CGFloat x = 16.0;
    CGFloat y = 24.0;
    CGFloat titleH = 24.0;
    CGFloat diagH = 320.0;
    CGFloat btnH = 44.0;
    CGFloat tipH = 20.0;
    CGFloat gap = 14.0;
    c.frame = self.view.bounds;
    self.diagTextView.frame = CGRectMake(x, y + titleH + gap, w, diagH);
    CGRect dr = self.diagTextView.frame;
    self.emptyTitleLabel.frame = CGRectMake(x, y, w, titleH);
    self.retryButton.frame = CGRectMake((self.view.bounds.size.width - 180.0) / 2.0, dr.origin.y + diagH + gap, 180.0, btnH);
    self.tipLabel.frame = CGRectMake(x, self.retryButton.frame.origin.y + btnH + gap, w, tipH);
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self layoutEmptyView];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self ft_removeNativeTables];
    self.states = [[self loadStates] mutableCopy] ?: [NSMutableDictionary dictionary];
    [self.ftTable reloadData];
}

// 导航栏「批量」菜单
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
            [weakSelf reloadApps];
        }];
        UIMenu *menu = [UIMenu menuWithTitle:@"批量设置" children:@[on, off, reload]];
        UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithTitle:@"批量"
                                                                 style:UIBarButtonItemStylePlain
                                                                target:nil action:nil];
        item.menu = menu;
        self.navigationItem.rightBarButtonItem = item;
    } else {
        self.navigationItem.rightBarButtonItem =
            [[UIBarButtonItem alloc] initWithTitle:@"全开"
                                             style:UIBarButtonItemStylePlain
                                            target:self
                                            action:@selector(setAllEnabledOn)];
    }
}

- (void)setAllEnabledOn { [self setAllEnabled:YES]; }

- (void)setAllEnabled:(BOOL)enabled {
    for (NSDictionary *a in self.allApps) self.states[a[@"id"]] = @(enabled);
    [self saveStates];
    [self.ftTable reloadData];
}

#pragma mark - 枚举与刷新

- (void)reloadApps {
    NSMutableArray<NSString *> *diag = [NSMutableArray array];
    NSArray<NSDictionary<NSString *, id> *> *apps = FTEnumAppsViaWorkspace(diag);
    if (apps.count == 0) apps = FTEnumAppsViaFilesystem(diag);
    if (apps.count == 0) apps = FTEnumAppsViaDirent(diag);

    NSMutableArray *sorted = [apps mutableCopy];
    [sorted sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] compare:b[@"name"] options:NSCaseInsensitiveSearch];
    }];
    self.allApps = sorted;
    self.visibleApps = sorted;

    BOOL empty = (self.allApps.count == 0);
    self.emptyView.hidden = !empty;
    self.ftTable.hidden = NO;
    if (empty) {
        self.diagTextView.text = [diag componentsJoinedByString:@"\n"];
        [self layoutEmptyView];
    }

    self.countLabel.text = [NSString stringWithFormat:@"已安装应用（%lu）· 开=生效 关=不生效 · 默认全开",
                            (unsigned long)self.allApps.count];
    UIView *hv = self.ftTable.tableHeaderView;
    if (!hv) {
        hv = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 34.0)];
        hv.autoresizingMask = UIViewAutoresizingFlexibleWidth;
        [hv addSubview:self.countLabel];
        self.countLabel.frame = hv.bounds;
        self.ftTable.tableHeaderView = hv;
    }
    self.countLabel.frame = hv.bounds;

    [self.ftTable reloadData];
}

#pragma mark - 搜索

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    NSString *q = (searchController.searchBar.text ?: @"").lowercaseString;
    if (q.length == 0) {
        self.visibleApps = self.allApps;
    } else {
        NSMutableArray *f = [NSMutableArray array];
        for (NSDictionary *a in self.allApps) {
            NSString *n = ([a[@"name"] lowercaseString] ?: @"");
            NSString *b = ([a[@"id"] lowercaseString] ?: @"");
            if ([n containsString:q] || [b containsString:q]) [f addObject:a];
        }
        self.visibleApps = f;
    }
    [self.ftTable reloadData];
}

#pragma mark - UITableViewDataSource / Delegate

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.visibleApps.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return self.visibleApps.count
        ? [NSString stringWithFormat:@"已安装应用（%lu）", (unsigned long)self.visibleApps.count]
        : @"";
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return @"开关打开 = 插件在此 App 生效；关闭 = 不生效。设置实时保存，无需注销。默认全部开启。";
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *cellId = @"FTAppCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellId];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                      reuseIdentifier:cellId];
        cell.accessoryView = [[UISwitch alloc] init];
        cell.imageView.layer.cornerRadius = 9.0;
        cell.imageView.clipsToBounds = YES;
        cell.textLabel.font = [UIFont systemFontOfSize:17];
    }
    NSDictionary *app = self.visibleApps[indexPath.row];
    NSString *bid = app[@"id"];
    cell.textLabel.text = app[@"name"];

    UIImage *icon = app[@"icon"] == [NSNull null] ? nil : app[@"icon"];
    if (!icon) {
        SEL iconSEL = @selector(_applicationIconImageForBundleIdentifier:format:scale:);
        if ([[UIImage class] respondsToSelector:iconSEL]) {
            @try {
                icon = ((UIImage *(*)(id, SEL, NSString *, NSInteger, CGFloat))objc_msgSend)
                    ([UIImage class], iconSEL, bid, 0, [UIScreen mainScreen].scale);
            } @catch (NSException *e) { icon = nil; }
        }
    }
    cell.imageView.image = icon;

    UISwitch *sw = (UISwitch *)cell.accessoryView;
    sw.onTintColor = [UIColor systemGreenColor];
    [sw removeTarget:self action:NULL forControlEvents:UIControlEventValueChanged];
    sw.on = [self isEnabledFor:bid];
    sw.tag = indexPath.row;
    [sw addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    return cell;
}

- (void)switchChanged:(UISwitch *)sw {
    if (sw.tag >= self.visibleApps.count) return;
    NSString *bid = self.visibleApps[sw.tag][@"id"];
    self.states[bid] = @(sw.on);
    [self saveStates];
}

@end
