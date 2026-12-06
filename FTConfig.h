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

+ (BOOL)isBundleAllowed:(NSString *)bundleId;

// 一次性迁移：若检测到"应用启用状态"里全部是关闭（用户点过一键全关），
// 清空一次，避免升级后整套插件静默失效。只执行一次。
+ (void)migrateClearAllOffIfNeeded;

// 文本替换映射（原文 -> 译文），持久化；UILabel setText: 时自动套用。
+ (NSDictionary *)replaceMap;
+ (NSString *)replacementForText:(NSString *)text;
+ (void)setReplacement:(NSString *)translated forText:(NSString *)original;

@end
