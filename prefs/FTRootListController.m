#import "FTRootListController.h"
#import <Preferences/PSListController.h>
#import <Preferences/PSSpecifier.h>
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
                if (!bid.length || [bid hasPrefix:@"com.apple."]) continue;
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
                if (!bid.length || [bid hasPrefix:@"com.apple."]) continue;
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

@interface FTRootListController ()
@property (nonatomic, strong) NSArray<NSDictionary<NSString *, id> *> *apps;
@property (nonatomic, strong) NSArray<NSString *> *appBundleIds;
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

- (NSArray *)specifiers {
    if (!_specifiers) {
        _specifiers = [self loadSpecifiersFromPlistName:@"Root" target:self];
        _specifiers = (NSMutableArray *)[self specifiersByAppendingAppSwitches:_specifiers];
    }
    return _specifiers;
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

    NSMutableArray *specs = [base mutableCopy];

    if (sorted.count == 0) {
        PSSpecifier *g = [PSSpecifier groupSpecifierWithName:
            [NSString stringWithFormat:@"生效应用：未能枚举到应用列表。\n%@", [diag componentsJoinedByString:@"\n"]]];
        [specs addObject:g];
        return specs;
    }

    PSSpecifier *group = [PSSpecifier groupSpecifierWithName:
        [NSString stringWithFormat:@"生效应用（%lu）· 开=生效 关=不生效 · 默认全开",
         (unsigned long)sorted.count]];
    [specs addObject:group];

    for (NSDictionary *app in sorted) {
        PSSpecifier *spec = [PSSpecifier preferenceSpecifierNamed:app[@"name"]
                                                           target:self
                                                              set:@selector(setPreferenceValue:specifier:)
                                                              get:@selector(readPreferenceValue:)
                                                           detail:nil
                                                             cell:PSSwitchCell
                                                             edit:nil];
        [spec setProperty:app[@"id"] forKey:@"key"];
        [spec setProperty:@YES forKey:@"default"];
        [spec setProperty:@YES forKey:@"ftAppSwitch"];
        [specs addObject:spec];
    }
    return specs;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"FT 翻译导航 Pro";
    [self buildBatchBarButton];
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
    _specifiers = nil;
    [self reloadSpecifiers];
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
        if (!v) return @YES; // 默认开启
        if ([v isKindOfClass:[NSNumber class]]) return v;
        if ([v isKindOfClass:[NSString class]]) return @([v boolValue]);
        return @YES;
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
