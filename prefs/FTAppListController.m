#import "FTAppListController.h"
#import <objc/runtime.h>

static NSString *const kAppStatesKey = @"应用启用状态";
static NSString *const kPrefsDomain = @"cn.llld.fyllldprefs";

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
@end

@implementation FTAppListController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"白名单应用";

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

    [self reloadAppSpecifiers];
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

    NSMutableArray *apps = [NSMutableArray array];           // 每项: @{@"id":..., @"name":..., @"icon":...}
    NSMutableArray *ids = [NSMutableArray array];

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
    }

    // 按名称排序
    [apps sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] compare:b[@"name"] options:NSCaseInsensitiveSearch];
    }];
    self.appBundleIds = [apps valueForKey:@"id"];

    NSMutableArray *specs = [NSMutableArray array];

    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:
        @"默认全部开启（装上即用）。关闭某 App 后插件才对它不生效；也可一键全开 / 全关。"];
    [specs addObject:group];

    // 一键全开 / 全关（放在 App 列表前面）
    PSSpecifier *allOn = [PSSpecifier preferenceSpecifierNamed:@"一键全部开启"
                                                        target:self
                                                           set:NULL
                                                           get:NULL
                                                        detail:nil
                                                          cell:PSButtonCell
                                                          edit:nil];
    [allOn setProperty:@"enableAllApps" forKey:@"action"];
    [allOn setProperty:@"ft_action_all_on" forKey:@"key"];
    [specs addObject:allOn];

    PSSpecifier *allOff = [PSSpecifier preferenceSpecifierNamed:@"一键全部关闭"
                                                         target:self
                                                            set:NULL
                                                            get:NULL
                                                         detail:nil
                                                           cell:PSButtonCell
                                                           edit:nil];
    [allOff setProperty:@"disableAllApps" forKey:@"action"];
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
                                          CFSTR("cn.llld.fyllldprefs.changed"),
                                          NULL, NULL, true);
    [self reloadAppSpecifiers];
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
                                          CFSTR("cn.llld.fyllldprefs.changed"),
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
