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

`应用启用状态` 是一个 `bundle id -> 是否生效` 的字典。表为空（全新安装）时默认全开；
一旦表里已有记录，就按勾选白名单判断：只有值为 `true` 的 App 生效，未勾选/不在表里的进程
（包括 icli 等非 App 进程）一律不生效。

## 已修的问题

1. **关掉生效的 App / 未勾选的进程仍然弹翻译框**：原来 App 开关是用 `CFPreferencesCopyAppValue`
   读的，它在某些进程里读不到别的域，结果整张表为空 → 每个 App 都按「默认开启」
   处理。现在 `FTConfig` 直接读上面那个 plist（带文件修改时间缓存），
   `CFPreferences` 只在读不到文件时兜底；已配置状态表后按勾选白名单判断。
   `Sources/Tweak.m` 的构造函数在打完 `ApelinLoaded` 标记后立刻检查
   `+[FTConfig processAllowed]`，未生效的进程不再安装任何钩子/监听器（完全不生效、不弹框）；
   设置关掉生效时也会关闭已显示的弹窗。桌面（SpringBoard）同样不生效。
   旧的 `migrateClearAllOffIfNeeded`（检测到「全部关闭」就把整张表清空）已停用，
   它会把用户主动点的关闭悄悄撤销。
2. **刚打开 App 就弹框**：根因是 `UIPasteboardChangedNotification` 在启动/激活时把剪贴板里
   已有的内容当成一次新复制。现在 `FTEngine` 在进程启动、回到前台、进入后台时只记录
   `changeCount` 基线（不读剪贴板内容），只响应 App 处于前台且激活满 0.8 秒后发生的
   剪贴板变化；启动时不再误弹框。
3. **弹框默认位置**：`FTPanelView` 的 `show` 改为按当前窗口 `safeAreaInsets.top + 12`
   定位到屏幕上半部分，不遮挡状态栏和灵动岛；拖动边界也限制在安全区内。
4. **设置里搜索 App 没效果**：`applySearchFilter` 原来是先写好 `_specifiers`
   再调 libprefs 的 `reloadSpecifiers`，后者会按 `Root.plist` 重新生成 specifier，
   把过滤结果整个换掉。现在过滤后只刷新表格（`reloadData`），不再走
   `reloadSpecifiers`；搜索框还加了取消按钮，输入前会保证应用列表已生成。
5. **切到别的 App / 桌面再回设置页变空白**：回到前台时 libprefs 可能已经清空内部
   specifier 缓存且不再走 `viewWillAppear`。`FTRootListController` 现在在
   `UIApplicationDidBecomeActiveNotification` 和 `viewWillAppear` 时都把 `ftSpecifiers`
   重新同步给 libprefs（KVC `specifiers`）并 `reloadData`，表格内容保持正常。

## 注意


- 仓库里的 `Makefile` / `.github/workflows/build.yml` 仍然是 Theos 构建（CI 用），
  所以 `Makefile` 的文件列表也已经指向 `Sources/Tweak.m`，别再加 Logos 语法。
- 不要用 `logify`、不要装 Theos；改动钩子时按 `apelin-tweak-development` 的规则写。
