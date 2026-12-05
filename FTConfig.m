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

+ (BOOL)isBundleAllowed:(NSString *)bundleId {
    NSString *bid = (bundleId ?: @"").lowercaseString;

    NSString *mode = [self appMode];
    if ([mode isEqualToString:@"whitelist"]) {
        if (!bid.length) return NO;
        for (NSString *t in [self bundleListForKey:@"白名单应用"]) {
            if ([bid isEqualToString:t] || [bid hasPrefix:[t stringByAppendingString:@"."]]) return YES;
        }
        return NO;
    }

    if ([mode isEqualToString:@"blacklist"]) {
        for (NSString *t in [self bundleListForKey:@"文字复制过滤"]) {
            if ([bid isEqualToString:t] || [bid hasPrefix:[t stringByAppendingString:@"."]]) return NO;
        }
        return YES;
    }

    return YES;
}

@end
