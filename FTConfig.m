#import "FTConfig.h"
#import "ApelinBootstrap.h"
#import <CoreFoundation/CoreFoundation.h>

static NSString *const kDomain = @"cn.ft.navtranslate";
static NSString *const kAppStatesKey = @"应用启用状态";
static NSString *const kReplaceMapKey = @"文本替换映射";

// roothide：cfprefsd 把这个域存进 jbroot 里
// （…/.jbroot-xxxx/var/mobile/Library/Preferences/cn.ft.navtranslate.plist），
// 原版靠 AutoPatches 改写路径，这里自己按 jbroot 解析；
// rootless：真机 /var/mobile/Library/Preferences 或 /var/jb 下。
// 两个位置都试，取修改时间最新的那个，避免读到旧副本。
static NSString *const kPrefsSystemPath = @"/var/mobile/Library/Preferences/cn.ft.navtranslate.plist";

static NSArray<NSString *> *FTPreferencesCandidates(void) {
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSString *boot = ApelinBootstrapPath(kPrefsSystemPath);
    if (boot.length && ![boot isEqualToString:kPrefsSystemPath]) [out addObject:boot];
    [out addObject:kPrefsSystemPath];
    return out;
}

static NSTimeInterval FTMtime(NSString *path) {
    if (!path) return -1;
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    NSDate *d = attrs[NSFileModificationDate];
    return d ? [d timeIntervalSince1970] : 0;
}

static NSString *FTPreferencesPath(void) {
    NSString *best = nil;
    NSTimeInterval bestTime = -1;
    for (NSString *p in FTPreferencesCandidates()) {
        NSTimeInterval t = FTMtime(p);
        if (t > 0 && t > bestTime) {
            best = p;
            bestTime = t;
        }
    }
    return best;
}

static NSDictionary *gPrefsCache = nil;
static NSTimeInterval gPrefsCacheMtime = -1;

@implementation FTConfig

#pragma mark - 设置读取（直接读文件，任何进程都拿得到）

// 设置面板把值写进 cn.ft.navtranslate 域，落到上面的 plist 文件。
// 直接读文件可以用文件修改时间判断是否需要重读，并且在沙盒里的 App 进程
// 也拿得到（CFPreferences 读别人的域在各进程表现并不一致，这是「明明关掉的
// App 还弹翻译框」的根源）。文件读不到时才退回 CFPreferences。
+ (NSDictionary *)prefs {
    NSString *path = FTPreferencesPath();
    NSTimeInterval mtime = FTMtime(path);

    if (path && gPrefsCache && mtime == gPrefsCacheMtime) {
        return gPrefsCache;
    }

    NSDictionary *d = nil;
    if (path) {
        d = [NSDictionary dictionaryWithContentsOfFile:path];
    }
    if (![d isKindOfClass:[NSDictionary class]]) {
        CFStringRef domain = (__bridge CFStringRef)kDomain;
        CFPreferencesAppSynchronize(domain);
        CFPropertyListRef raw = CFPreferencesCopyMultiple(NULL, domain,
                                                          kCFPreferencesCurrentUser,
                                                          kCFPreferencesAnyHost);
        d = (__bridge_transfer NSDictionary *)raw;
    }
    if (![d isKindOfClass:[NSDictionary class]]) d = @{};

    gPrefsCache = d;
    gPrefsCacheMtime = mtime;
    return d;
}

+ (void)invalidateCache {
    gPrefsCache = nil;
    gPrefsCacheMtime = -1;
}

+ (NSString *)prefsFilePath {
    return FTPreferencesPath();
}

+ (id)objectForKey:(NSString *)key {
    if (!key.length) return nil;
    return [self prefs][key];
}

+ (BOOL)boolForKey:(NSString *)key defaultValue:(BOOL)def {
    id v = [self objectForKey:key];
    if (!v) return def;
    if ([v isKindOfClass:[NSNumber class]]) return [v boolValue];
    if ([v isKindOfClass:[NSString class]]) return [v boolValue];
    return def;
}

+ (NSString *)stringForKey:(NSString *)key defaultValue:(NSString *)def {
    id v = [self objectForKey:key];
    if ([v isKindOfClass:[NSString class]] && [v length]) return v;
    if ([v isKindOfClass:[NSNumber class]]) return [v stringValue];
    return def;
}

+ (BOOL)copyEnabled {
    return [self boolForKey:@"开启文字复制" defaultValue:YES];
}

+ (BOOL)popupEnabled {
    return [self boolForKey:@"开启复制弹出" defaultValue:YES];
}

+ (BOOL)autoTranslate {
    return [self boolForKey:@"复制一键翻译" defaultValue:YES];
}

+ (NSString *)targetLanguage {
    NSString *s = [self stringForKey:@"翻译输出语言" defaultValue:@"zh"];
    return s.length ? s : @"zh";
}

+ (NSString *)baiduAppId {
    return [self stringForKey:@"百度id" defaultValue:@""];
}

+ (NSString *)baiduKey {
    return [self stringForKey:@"百度key" defaultValue:@""];
}

+ (NSString *)appMode {
    NSString *s = [self stringForKey:@"生效模式" defaultValue:@"all"];
    if ([s isEqualToString:@"whitelist"] || [s isEqualToString:@"blacklist"]) return s;
    return @"all";
}

+ (NSString *)service {
    NSString *s = [self stringForKey:@"翻译接口" defaultValue:@"auto"];
    if ([s isEqualToString:@"baidu"] || [s isEqualToString:@"google"]) return s;
    return @"auto";
}

+ (NSArray<NSString *> *)bundleListForKey:(NSString *)key {
    NSString *filter = [self stringForKey:key defaultValue:@""];
    if (!filter.length) return @[];
    NSCharacterSet *sep = [NSCharacterSet characterSetWithCharactersInString:@",，\n"];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *item in [filter componentsSeparatedByCharactersInSet:sep]) {
        NSString *t = [item stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (t.length) [out addObject:t.lowercaseString];
    }
    return out;
}

#pragma mark - 每个 App 的生效开关

+ (NSDictionary *)appStates {
    id raw = [self prefs][kAppStatesKey];
    if ([raw isKindOfClass:[NSDictionary class]]) return raw;

    CFStringRef domain = (__bridge CFStringRef)kDomain;
    CFPreferencesAppSynchronize(domain);
    CFPropertyListRef r = CFPreferencesCopyAppValue((__bridge CFStringRef)kAppStatesKey, domain);
    NSDictionary *d = (__bridge_transfer NSDictionary *)r;
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
}

+ (void)writeAppStates:(NSDictionary *)states {
    CFStringRef domain = (__bridge CFStringRef)kDomain;
    if (states) {
        CFPreferencesSetAppValue((__bridge CFStringRef)kAppStatesKey,
                                 (__bridge CFPropertyListRef)states, domain);
    }
    CFPreferencesAppSynchronize(domain);
    [self invalidateCache];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("cn.ft.navtranslate.changed"),
                                         NULL, NULL, true);
}

+ (BOOL)appEnabledForBundle:(NSString *)bundleId defaultValue:(BOOL)def {
    if (!bundleId.length) return def;
    id v = [self appStates][bundleId];
    if (!v) return def;
    if ([v isKindOfClass:[NSNumber class]]) return [v boolValue];
    if ([v isKindOfClass:[NSString class]]) return [v boolValue];
    return def;
}

+ (void)setAppEnabled:(BOOL)enabled forBundle:(NSString *)bundleId {
    if (!bundleId.length) return;
    NSMutableDictionary *states = [[self appStates] mutableCopy] ?: [NSMutableDictionary dictionary];
    states[bundleId] = @(enabled);
    [self writeAppStates:states];
}

+ (void)setAllAppsEnabled:(BOOL)enabled bundleIds:(NSArray<NSString *> *)bundleIds {
    NSMutableDictionary *states = [[self appStates] mutableCopy] ?: [NSMutableDictionary dictionary];
    for (NSString *bid in bundleIds) {
        if ([bid isKindOfClass:[NSString class]] && bid.length) {
            states[bid] = @(enabled);
        }
    }
    [self writeAppStates:states];
}

+ (BOOL)isBundleAllowed:(NSString *)bundleId {
    if (!bundleId.length) return NO;

    NSString *bid = bundleId.lowercaseString;

    // 默认全开：装上即用。只有应用列表里被显式关闭的 App 才不生效。
    BOOL explicitlyOff = ![self appEnabledForBundle:bundleId defaultValue:YES];
    if (explicitlyOff) return NO;

    // 尊重"文字复制过滤"黑名单
    for (NSString *t in [self bundleListForKey:@"文字复制过滤"]) {
        if ([bid isEqualToString:t] || [bid hasPrefix:[t stringByAppendingString:@"."]]) return NO;
    }
    return YES;
}

// 带缓存的本进程生效判断：长按/复制路径会被频繁调用，不能每次都读盘。
// 缓存 0.4 秒，并在设置变化（Darwin 通知 / 文件修改时间变化）时立刻失效。
+ (BOOL)processAllowed {
    static BOOL cached = NO;
    static CFAbsoluteTime cachedAt = 0;
    static NSString *cachedBundle = nil;

    NSString *bid = [NSBundle mainBundle].bundleIdentifier ?: @"";
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();

    if (cachedBundle && [cachedBundle isEqualToString:bid] && (now - cachedAt) < 0.4) {
        return cached;
    }

    BOOL allowed = [self isBundleAllowed:bid];
    // 桌面（SpringBoard）不是 App，不该在桌面上弹翻译框
    if (allowed && [bid.lowercaseString isEqualToString:@"com.apple.springboard"]) allowed = NO;

    cachedBundle = [bid copy];
    cachedAt = now;
    cached = allowed;
    return allowed;
}

// 旧版曾在"全部关闭"后把整张表清空，导致用户的关闭操作被悄悄撤销。
// 现在默认就是全开，不再需要这个迁移，保留空实现避免旧调用点。
+ (void)migrateClearAllOffIfNeeded {
}

#pragma mark - 文本替换映射

+ (NSDictionary *)replaceMap {
    id raw = [self prefs][kReplaceMapKey];
    if ([raw isKindOfClass:[NSDictionary class]]) return raw;

    CFStringRef domain = (__bridge CFStringRef)kDomain;
    CFPreferencesAppSynchronize(domain);
    CFPropertyListRef r = CFPreferencesCopyAppValue((__bridge CFStringRef)kReplaceMapKey, domain);
    NSDictionary *d = (__bridge_transfer NSDictionary *)r;
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
}

+ (NSString *)replacementForText:(NSString *)text {
    if (!text.length) return nil;
    NSString *key = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: text;
    NSString *v = [self replaceMap][key];
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

+ (void)setReplacement:(NSString *)translated forText:(NSString *)original {
    if (!original.length || !translated.length) return;
    NSString *key = [original stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!key.length) return;
    NSMutableDictionary *m = [[self replaceMap] mutableCopy] ?: [NSMutableDictionary dictionary];
    m[key] = translated;
    CFStringRef domain = (__bridge CFStringRef)kDomain;
    CFPreferencesSetAppValue((__bridge CFStringRef)kReplaceMapKey,
                             (__bridge CFPropertyListRef)m, domain);
    CFPreferencesAppSynchronize(domain);
    [self invalidateCache];
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("cn.ft.navtranslate.changed"),
                                         NULL, NULL, true);
}

@end
