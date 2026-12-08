# FT 翻译导航 Pro

对 `FT悬浮文本增强替换翻译汉化 2.3.1-3`（`cn.llld.qsyy`）的逆向复刻版，只保留「长按复制 → 翻译悬浮窗 → 复制原文 / 复制译文 / 浏览器 / 导航 / Filza」这条主链路，代码全部重写，可编译为无根（rootless）包，并带 `roothide` 自动补丁软链，可直接装在隐根（roothide）环境。

---

## 一、原插件功能原理（逆向结论）

原包结构：

| 文件 | 说明 |
|---|---|
| `Library/MobileSubstrate/DynamicLibraries/FToolPlus.dylib` | 全部逻辑，1.1 MB，arm64 + arm64e 胖二进制，纯 Objective-C（链接 Swift 运行库但无 Swift 代码） |
| `FToolPlus.plist` | 注入过滤器，`Bundles = com.apple.UIKit` → 全 App 注入 |
| `FToolPlus.dylib.roothidepatch` | 指向 `/usr/lib/DynamicPatches/AutoPatches.dylib`，隐根环境的路径自动翻译 |
| `PreferenceBundles/fyllldprefs.bundle` | 设置界面（自定义二进制）+ 颜色表 / 排序表 |

### 1. 配置读取

所有行为都挂在同一个 plist 上：

```
/var/mobile/Library/Preferences/cn.llld.fyllldprefs.plist
```

逆向出来的键（与原插件完全一致）：

| 键 | 类型 | 作用 |
|---|---|---|
| `开启文字复制` | Bool | 长按复制总开关 |
| `文字复制过滤` | String | 不生效的 Bundle ID，逗号/中文逗号分隔 |
| `异常视图过滤` | String | 额外过滤的父视图类名 |
| `开启复制弹出` | Bool | 剪贴板变化时弹悬浮窗 |
| `复制一键翻译` | Bool | 弹窗后自动翻译 |
| `翻译输出语言` | String | 目标语言，默认 `zh` |
| `百度id` / `百度key` | String | 百度翻译开放平台 APPID / 密钥 |
| `悬浮球X横向` / `悬浮球Y纵向` | Float | 悬浮窗坐标 |

### 2. 触发链路（核心）

```
+[UILabel(LongPressCopy) load]
        └─ dispatch_once → swizzle -[UILabel didMoveToSuperview]
                └─ swizzled_didMoveToSuperview
                      ├─ 读 plist：开关 / 黑名单（含 com.tencent.xin、com.ss.iphone.ugc.Aweme 等默认值）
                      ├─ 过滤父视图类名（QQMoreOptionContentView、MCTFTPopOverMenuCell、CKMessageEntryRichTextView…）
                      ├─ 过滤文字（"按住 说话"、"提出问题"）
                      └─ -[UIView setupLongPressCopy]
                            └─ setUserInteractionEnabled:YES
                               + UILongPressGestureRecognizer(minimumPressDuration≈0.5, action=longPress:)

-[UIView longPress:]  (state == Began)
        ├─ 取文字：UILabel.text / UIButton.titleLabel.text / UITextField.text / UITextView.text
        ├─ UIPasteboard.generalPasteboard.string = text
        ├─ AudioServicesPlaySystemSound(0x5f0)          // 复制提示音
        └─ dispatch_after(0.1s) → LLViewModel showTextPanel

-[LLViewModel showTextPanel]
        └─ dispatch_after(0.3s) → 读坐标配置 → 在 keyWindow 上创建 floatingView / contentView
              └─ sendAction 打开文本面板（复制一键翻译开着就直接请求翻译）

-[LLFloatingViewController translateText:] → -wzjhButtonClicked:selectedText:
        ├─ 组 URL → NSURLSession 请求 → 解析 JSON
        └─ -showAlertWithTitle:message:originalText:translatedText:
              └─ MovableAlertViewllld（可拖动 / 可双指缩放的翻译框）
```

另外两条并行的入口：

- `UIResponder(CustomMenuItems)`：往系统编辑菜单塞自定义项（复制/粘贴/剪切/分享/全选/**翻译文本**/朗读/拼音…），`Translatetext:` 就是菜单里的「翻译」。
- `UITextView(hookllld)` / `UITextField(llldhook)`：给文本控件加 `synth` 属性与长按处理；`UIView(makeDraggableAndZoomable)` 提供拖动、捏合缩放、双击、长按手势。
- `LLViewModel` 同时监听 `UIPasteboardChangedNotification`，所以**任何来源的复制**都会触发悬浮窗，而不只是长按。

### 3. 翻译接口

逆向出的请求模板（百度翻译开放平台）：

```
https://fanyi-api.baidu.com/api/trans/vip/translate
    ?q=%@&from=auto&to=%@&appid=%@&salt=%d&sign=%@
```

- `sign` = `MD5(appid + q + salt + key)`（原插件里同时存在 `SHA256HashString` 与 `%@%@%d%@` 拼接，签名串就是这四段）
- 解析 `trans_result[0].dst`
- 错误提示文案：`翻译错误` / `百度翻译ID或key不存在，请检查你的输入` / `没有需要翻译的文本`
- 另有网页兜底：`https://translate.google.com/?sl=auto&tl=%@&text=%@`
- 语言判断：`isChinese` 命中时目标语言切到英文（`zh-TW` 等也在字符串表里）

### 4. 翻译框（MovableAlertViewllld）

| 成员 | 说明 |
|---|---|
| `originalTextView` / `translatedTextView` | 原文 / 译文，两个 UITextView |
| `moveRecognizer` / `pinchRecognizer` | 拖动 + 双指缩放 |
| `synth` (AVSpeechSynthesizer) | 朗读 |

按钮（字符串表里一一对应）：
`分享原文`、`分享翻译`、`复制原文`、`复制翻译`、`朗读原文`、`朗读翻译`、`直接替换`、`恢复默认`、`停止朗读`、`关闭窗口`；
菜单标识：`copyOriginal` / `copyTranslated` / `readOriginal` / `readTranslated` / `modify` / `useOriginalText` / `Restoredefault`。

### 5. 浏览器 / 导航 / Filza

全部走 `UIApplication openURL:`，scheme 常量在二进制里可直接取到：

| 功能 | URL |
|---|---|
| 百度搜索 | `https://www.baidu.com/s?word=%@` |
| 谷歌 / 必应 | `https://www.google.com/search?q=%@` / `https://www.bing.com/search?q=%@` |
| 苹果地图导航 | `maps://maps.apple.com/?q=%@` |
| 百度地图 | `baidumap://map/place/search?query=%@` |
| 高德地图 | `iosamap://path?sourceApplication=launch&backScheme=launch:&dname=%@&dev=0&m=0&t=0` |
| Filza | `filza://%@`（文本是路径时拼路径，否则 `filza://` 或 `filza:///var/mobile/Documents/`） |

---

## 二、本复刻版做了什么

| 文件 | 作用 |
|---|---|
| `Sources/Tweak.m` | 注入入口（原 `Tweak.xm`，已改为普通 Objective-C + MSHookMessageEx）：UILabel 长按、UITextView/UITextField 编辑菜单「翻译」、剪贴板监听 |
| `FTEngine.m` | 长按手势挂载、复制、去重、弹窗调度 |
| `FTPanelView.m` | 翻译悬浮窗（拖动 / 捏合缩放 / 六个按钮） |
| `FTTranslator.m` | 百度接口（MD5 签名）+ 免密钥备用接口 |
| `FTConfig.m` | 读取原插件同名 plist 与同名键，设置项完全兼容 |
| `prefs/` | 设置面板（开关 / 语言 / 百度 id、key / 过滤） |

行为对齐点：

- 长按 UILabel（含 UIButton 的 titleLabel、聊天气泡文字）→ 复制 + 提示音 + 弹窗，0.45 s 触发；
- `UILabel.didMoveToSuperview` 时自动挂手势，和原插件同一切入点；
- 任何来源的复制（系统「拷贝」、其他 App）都会弹窗；
- 悬浮窗：拖动、双指缩放、原文/译文双栏、复制原文/复制译文/**替换**/浏览器/导航/Filza；
- 「替换」：把译文写回原文所在的 label 并持久化「原文→译文」映射，之后该 label 再次显示原文时自动呈现译文；
- 生效应用：默认全部开启（装上即用），「应用开关列表」里关闭的 App 不生效，支持一键全部开启 / 全部关闭；
- 文本控件里选中文字后，编辑菜单出现「翻译」；
- 设置项沿用 `cn.llld.fyllldprefs` 的键名，原插件设置过的开关可以直接生效。

与原版的差异（有意为之）：

- 去掉文件管理器、下载器、录屏、OCR、崩溃日志等与本次需求无关的模块；
- 百度 key 留空时自动使用免密钥备用接口，开箱即用；填了 id/key 就走百度；
- 翻译框改为纯代码布局，不再依赖图片资源。

---

## 三、编译

### 在越狱设备上用 Apelin 构建（当前工作区的方式）

工作区已经改成用设备自带工具链编译：`apelin/build.sh` 负责编 tweak、编设置面板、
签名、打包，Apelin 的 `apelin_project_build` 直接调用它，产物是一个 `.deb`。
细节见 `AGENTS.md`。

### GitHub Actions（推荐）

推送到仓库后自动跑 `.github/workflows/build.yml`（使用 `roothide/theos` + `THEOS_PACKAGE_SCHEME=roothide`），产物在 Actions → Artifacts → `ft-translate-deb-roothide`。

### 本地（macOS + Theos）

```bash
export THEOS=~/theos
make package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide
```

> 本地构建 roothide 包需要使用 `roothide/theos`（`git clone --recursive https://github.com/roothide/theos.git ~/theos`），官方 theos 无 roothide 方案。
> 若要用官方 theos 构建无根包，改为 `THEOS_PACKAGE_SCHEME=rootless`。

产物：`packages/com.ft.navtranslate.pro_1.0.0_iphoneos-arm64.deb`（rootless）或 `iphoneos-arm64e`（roothide）。

## 四、安装

- **roothide（隐根）**：Sileo / Zebra 直接安装即可，`rootless-compat` 会把 `/var/jb` 路径翻译到隐根目录；包内已带 `FTTranslate.dylib.roothidepatch → /usr/lib/DynamicPatches/AutoPatches.dylib`。
- **Dopamine / 其他无根**：直接安装。
- 安装后到「设置 → FT 翻译增强」确认开关；修改设置后建议注销一次（respring）。

## 五、已知限制

- 聊天列表类界面（UITableViewCell / UICollectionViewCell 内的文字）不挂长按手势，避免破坏 App 自身的长按菜单；这类场景用系统「拷贝」仍会触发弹窗。
- 百度接口需要自己在开放平台申请 APPID/密钥；未填写时走免密钥接口，长文本可能被截断。
- iOS 16+ 的编辑菜单走 `buildMenuWithBuilder:`，个别 App 自绘菜单可能不显示「翻译」项。
