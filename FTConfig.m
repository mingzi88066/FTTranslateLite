#import "FTConfig.h"

static NSString *const kPrefsPath = @"/var/mobile/Library/Preferences/cn.llld.fyllldprefs.plist";
static NSString *const kPrefsPathJB = @"/var/jb/var/mobile/Library/Preferences/cn.llld.fyllldprefs.plist";

@implementation FTConfig

+ (NSDictionary *)prefs {
    static NSDictionary *cache = nil;
    static NSTimeInterval cacheTime = 0;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cacheTime = 0;
    });

    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *path = nil;
    if ([fm fileExistsAtPath:kPrefsPath]) {
        path = kPrefsPath;
    } else if ([fm fileExistsAtPath:kPrefsPathJB]) {
        path = kPrefsPathJB;
    }
    if (!path) {
        return @{};
    }

    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
    NSTimeInterval mtime = [[attrs fileModificationDate] timeIntervalSince1970];
    if (cache && mtime == cacheTime) {
        return cache;
    }
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
    if (![d isKindOfClass:[NSDictionary class]]) {
        d = @{};
    }
    cache = d;
    cacheTime = mtime;
    return d;
}

+ (id)objectForKey:(NSString *)key {
    if (!key.length) return nil;
    id v = [self prefs][key];
    return v;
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

static NSString *const kAppStatesKey = @"应用启用状态";

+ (NSDictionary *)appStates {
    CFStringRef domain = CFSTR("cn.llld.fyllldprefs");
    // 强制同步磁盘，避免设置面板写入后 tweak 进程读到旧缓存
    CFPreferencesAppSynchronize(domain);
    CFPropertyListRef raw = CFPreferencesCopyAppValue((__bridge CFStringRef)kAppStatesKey, domain);
    NSDictionary *d = (__bridge_transfer NSDictionary *)raw;
    return [d isKindOfClass:[NSDictionary class]] ? d : @{};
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
    CFStringRef domain = CFSTR("cn.llld.fyllldprefs");
    CFPreferencesSetAppValue((__bridge CFStringRef)kAppStatesKey,
                             (__bridge CFPropertyListRef)states, domain);
    CFPreferencesAppSynchronize(domain);
}

+ (void)setAllAppsEnabled:(BOOL)enabled bundleIds:(NSArray<NSString *> *)bundleIds {
    NSMutableDictionary *states = [[self appStates] mutableCopy] ?: [NSMutableDictionary dictionary];
    for (NSString *bid in bundleIds) {
        if ([bid isKindOfClass:[NSString class]] && bid.length) {
            states[bid] = @(enabled);
        }
    }
    CFStringRef domain = CFSTR("cn.llld.fyllldprefs");
    CFPreferencesSetAppValue((__bridge CFStringRef)kAppStatesKey,
                             (__bridge CFPropertyListRef)states, domain);
    CFPreferencesAppSynchronize(domain);
}

#pragma mark - 文本替换映射

static NSString *const kReplaceMapKey = @"文本替换映射";
static NSDictionary *gReplaceMapCache = nil;
static NSTimeInterval gReplaceMapCacheTime = 0;

static void FTReplaceMapInvalidate(CFNotificationCenterRef center, void *observer,
                                   CFStringRef name, const void *object,
                                   CFDictionaryRef userInfo) {
    gReplaceMapCache = nil;
    gReplaceMapCacheTime = 0;
}

+ (NSDictionary *)replaceMap {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(),
                                        NULL, FTReplaceMapInvalidate,
                                        CFSTR("cn.llld.fyllldprefs.changed"), NULL,
                                        CFNotificationSuspensionBehaviorDeliverImmediately);
    });

    CFStringRef domain = CFSTR("cn.llld.fyllldprefs");
    CFPreferencesAppSynchronize(domain);
    // 用文件 mtime 作为缓存有效性的轻量判断
    NSString *path = nil;
    for (NSString *p in @[@"/var/mobile/Library/Preferences/cn.llld.fyllldprefs.plist",
                          @"/var/jb/var/mobile/Library/Preferences/cn.llld.fyllldprefs.plist"]) {
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) { path = p; break; }
    }
    NSTimeInterval mtime = 0;
    if (path) {
        mtime = [[[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil][NSFileModificationDate] timeIntervalSince1970];
    }
    if (gReplaceMapCache && mtime == gReplaceMapCacheTime) return gReplaceMapCache;

    CFPropertyListRef raw = CFPreferencesCopyAppValue((__bridge CFStringRef)kReplaceMapKey, domain);
    NSDictionary *d = (__bridge_transfer NSDictionary *)raw;
    NSDictionary *result = [d isKindOfClass:[NSDictionary class]] ? d : @{};
    gReplaceMapCache = result;
    gReplaceMapCacheTime = mtime;
    return result;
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
    gReplaceMapCache = [m copy];
    CFStringRef domain = CFSTR("cn.llld.fyllldprefs");
    CFPreferencesSetAppValue((__bridge CFStringRef)kReplaceMapKey,
                             (__bridge CFPropertyListRef)m, domain);
    CFPreferencesAppSynchronize(domain);
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                         CFSTR("cn.llld.fyllldprefs.changed"),
                                         NULL, NULL, true);
}

// 一次性迁移：用户若点过"一键全部关闭"，plist 里会留下一整片 false，
// 之后即使代码默认全开，isBundleAllowed 仍会全部判为不生效（静默失效）。
// 这里检测"条目很多且全是关闭"，清空一次并打标记，只做一回。
+ (void)migrateClearAllOffIfNeeded {
    CFStringRef domain = CFSTR("cn.llld.fyllldprefs");
    CFPreferencesAppSynchronize(domain);

    CFPropertyListRef doneRaw = CFPreferencesCopyAppValue(CFSTR("v2_cleared_all_off"), domain);
    BOOL done = [(__bridge_transfer NSNumber *)doneRaw boolValue];
    if (done) return;

    NSDictionary *states = [self appStates];
    BOOL cleared = NO;
    if (states.count >= 5) {          // 至少 5 条才算"一键全关"批量写入
        BOOL allOff = YES;
        for (id v in states.allValues) {
            if ([v respondsToSelector:@selector(boolValue)] && [v boolValue]) {
                allOff = NO;
                break;
            }
        }
        if (allOff) {
            CFPreferencesSetAppValue((__bridge CFStringRef)kAppStatesKey, NULL, domain);
            cleared = YES;
        }
    }

    CFPreferencesSetAppValue(CFSTR("v2_cleared_all_off"),
                             (__bridge CFPropertyListRef)@YES, domain);
    CFPreferencesAppSynchronize(domain);

    if (cleared) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFSTR("cn.llld.fyllldprefs.changed"),
                                             NULL, NULL, YES);
    }
}

+ (BOOL)isBundleAllowed:(NSString *)bundleId {
    if (!bundleId.length) return NO;

    NSString *bid = bundleId.lowercaseString;

    // 默认全开：装上即用。只有应用列表里被显式关闭的 App 才不生效。
    // （从未设置过的 App 走 defaultValue:YES，因此新装/升级后立即可用。）
    BOOL explicitlyOff = ![self appEnabledForBundle:bundleId defaultValue:YES];
    if (explicitlyOff) return NO;

    // 尊重"文字复制过滤"黑名单
    for (NSString *t in [self bundleListForKey:@"文字复制过滤"]) {
        if ([bid isEqualToString:t] || [bid hasPrefix:[t stringByAppendingString:@"."]]) return NO;
    }
    return YES;
}

@end
