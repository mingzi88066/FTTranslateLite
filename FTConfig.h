#import <Foundation/Foundation.h>

@interface FTConfig : NSObject

+ (NSDictionary *)prefs;
+ (BOOL)boolForKey:(NSString *)key defaultValue:(BOOL)def;
+ (NSString *)stringForKey:(NSString *)key defaultValue:(NSString *)def;

+ (BOOL)copyEnabled;      // 开启文字复制
+ (BOOL)popupEnabled;     // 开启复制弹出
+ (BOOL)autoTranslate;    // 复制一键翻译
+ (NSString *)targetLanguage; // 翻译输出语言
+ (NSString *)baiduAppId; // 百度id
+ (NSString *)baiduKey;   // 百度key

+ (NSString *)appMode;    // all / whitelist / blacklist
+ (NSString *)service;    // auto / baidu / google
+ (NSArray<NSString *> *)bundleListForKey:(NSString *)key;

// 每个 App 的生效开关（二级菜单）。未设置时按 defaultValue 处理。
+ (BOOL)appEnabledForBundle:(NSString *)bundleId defaultValue:(BOOL)def;
+ (void)setAppEnabled:(BOOL)enabled forBundle:(NSString *)bundleId;
+ (void)setAllAppsEnabled:(BOOL)enabled bundleIds:(NSArray<NSString *> *)bundleIds;
+ (NSDictionary *)appStates;   // bundle id -> 是否生效

+ (BOOL)isBundleAllowed:(NSString *)bundleId;

// 本进程是否生效：isBundleAllowed(mainBundle) 的带缓存版本，
// 由 cn.ft.navtranslate.changed 通知与文件修改时间失效。
+ (BOOL)processAllowed;
+ (void)invalidateCache;

// 当前解析到的设置文件路径（诊断用，可能为 nil）
+ (NSString *)prefsFilePath;

// 兼容旧调用（曾在桌面/系统进程里误触发），保留空实现。
+ (void)migrateClearAllOffIfNeeded;

// 文本替换映射（原文 -> 译文），持久化；UILabel setText: 时自动套用。
+ (NSDictionary *)replaceMap;
+ (NSString *)replacementForText:(NSString *)text;
+ (void)setReplacement:(NSString *)translated forText:(NSString *)original;

@end
