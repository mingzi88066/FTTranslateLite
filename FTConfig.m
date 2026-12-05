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

+ (BOOL)isBundleExcluded:(NSString *)bundleId {
    if (!bundleId.length) return NO;
    NSString *filter = [self stringForKey:@"文字复制过滤" defaultValue:@""];
    if (!filter.length) return NO;
    NSCharacterSet *sep = [NSCharacterSet characterSetWithCharactersInString:@",，"];
    NSArray *items = [filter componentsSeparatedByCharactersInSet:sep];
    for (NSString *item in items) {
        NSString *t = [item stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (t.length && ([t isEqualToString:bundleId] ||
                         (bundleId.length > t.length && [bundleId hasPrefix:t]))) {
            return YES;
        }
    }
    return NO;
}

@end
