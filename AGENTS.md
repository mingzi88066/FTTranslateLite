# 工作区说明（给后续会话）

本目录是 `mingzi88066/FTTranslateLite`（FT 翻译导航 Pro）的导入副本。
仓库原本是 **Theos + Logos** 工程，本机没有 Theos，所以已经改造成用本机
工具链直接编译，由 `apelin/build.sh` 出包。

## 构建 / 安装 / 测试

- 构建：`apelin_project_build`（`apelin-project.json` 里声明了
  `external.script = apelin/build.sh`）。脚本做四件事：
  1. `clang -dynamiclib` 编 tweak：`Sources/Tweak.m FTConfig.m FTEngine.m
     FTTranslator.m FTPanelView.m`，链接 substrate（stub 在 Apelin 的
     tweak 开发扩展里）、UIKit/Foundation/AVFoundation/AudioToolbox/
     QuartzCore/CoreGraphics；
  2. `clang -bundle` 编设置面板：`prefs/FTRootListController.m
     prefs/FTAppListController.m`，用 Apelin preferences 扩展的
     `Preferences.framework` stub 链接（**不要**再用 `-undefined dynamic_lookup`）；
  3. `ldid -S` 签名，按目标 bootstrap 摆成
     `Library/MobileSubstrate/DynamicLibraries/` +
     `Library/PreferenceBundles/FTNavTranslatePrefs.bundle/` +
     `Library/PreferenceLoader/Preferences/`；
  4. `dpkg-deb -b` 写出唯一的 .deb。
- roothide 只编 `arm64e`，rootless 编 `arm64 + arm64e` 后 `lipo` 合并。
- clang/ld 是真实路径下的工具链，**不认 roothide 的路径重写**：脚本里给
  编译器的路径都用真实绝对路径（扩展头文件位置从 `command -v clang` 推出来）。
  shell 里 `cd` 到 `$APELIN_PROJECT_ROOT` 后用相对路径也可以。
- 安装：`apelin_package_install`。若设备上还装着从别处（Sileo / 仓库
  `dist/latest.deb`）装的 `com.ft.navtranslate.pro`，Apelin 会拒绝覆盖，
  需要用户先在包管理器里卸载旧包。
- 验证加载：`apelin_package_confirm_loaded`，target 用任意 App（例如
  `com.apple.Preferences`）——tweak 的过滤器是 `Classes: UIApplication`，
  所有 App 都会加载；构造函数的 `ApelinLoaded <build id>` 日志行必须保留。

## 代码结构

| 文件 | 作用 |
|---|---|
| `Sources/Tweak.m` | 注入入口（原来的 `Tweak.xm`，已改成 `MSHookMessageEx`） |
| `FTEngine.m` | 长按手势、文字提取、弹窗调度 |
| `FTPanelView.m` | 翻译悬浮窗 |
| `FTTranslator.m` | 百度接口（MD5 签名）+ 免密钥兜底 |
| `FTConfig.m` | 读设置、每个 App 的生效判断、原文→译文替换表 |
| `prefs/FTRootListController.m` | 设置主页：开关 + 搜索框 + 追加的 App 开关 |
| `prefs/FTAppListController.m` | 旧的独立应用列表页（没有入口，保留未使用） |

设置都写在 `cn.ft.navtranslate` 域。**真机上的实际落点**（roothide）：
`…/.jbroot-xxxx/var/mobile/Library/Preferences/cn.ft.navtranslate.plist`
（真实系统的 `/var/mobile/Library/Preferences` 里没有它）。原版仓库靠包内
`FTNavTranslate.dylib.roothidepatch → AutoPatches.dylib` 让系统自动改写路径；
本包不带这个补丁，所以 `FTConfig` 在运行时用 `ApelinBootstrapPath` 解析
jbroot 路径，并与真实系统路径一起取修改时间最新的那份（`FTPreferencesPath`）。

诊断：每个进程启动时会打一行 `FTProbe <bundle id> path=… states=N id=1 key=1 allowed=0/1`
（subsystem `com.ft.navtranslate.pro`）。用
`icli log syslog --seconds 14 --subsystem com.ft.navtranslate.pro --message-contains '<bundle id>'`
可以看某个 App 里到底读到了什么、是否生效。

`应用启用状态` 是一个 `bundle id -> 是否生效` 的字典，缺省视为开启。

## 已修的两个问题（v2.8.0）

1. **关掉生效的 App 仍然弹翻译框**：原来 App 开关是用 `CFPreferencesCopyAppValue`
   读的，它在某些进程里读不到别的域，结果整张表为空 → 每个 App 都按「默认开启」
   处理。现在 `FTConfig` 直接读上面那个 plist（带文件修改时间缓存），
   `CFPreferences` 只在读不到文件时兜底；并且所有入口（长按、窗口旁听、剪贴板、
   编辑菜单、UILabel 替换）统一走 `+[FTConfig processAllowed]`，没开的 App
   连手势都不挂；桌面（SpringBoard）不再弹框。
   旧的 `migrateClearAllOffIfNeeded`（检测到「全部关闭」就把整张表清空）已停用，
   它会把用户主动点的关闭悄悄撤销。
2. **设置里搜索 App 没效果**：`applySearchFilter` 原来是先写好 `_specifiers`
   再调 libprefs 的 `reloadSpecifiers`，后者会按 `Root.plist` 重新生成 specifier，
   把过滤结果整个换掉。现在过滤后只刷新表格（`reloadData`），不再走
   `reloadSpecifiers`；搜索框还加了取消按钮，输入前会保证应用列表已生成。

## 注意

- 仓库里的 `Makefile` / `.github/workflows/build.yml` 仍然是 Theos 构建（CI 用），
  所以 `Makefile` 的文件列表也已经指向 `Sources/Tweak.m`，别再加 Logos 语法。
- 不要用 `logify`、不要装 Theos；改动钩子时按 `apelin-tweak-development` 的规则写。
