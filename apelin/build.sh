#!/bin/sh
# 用本机工具链编译这个仓库（原仓库是 Theos 工程，本机没有 Theos）。
# Apelin 的 apelin_project_build 调用本脚本，产物是唯一的 .deb。
set -eu
: "${APELIN_PACKAGE_DIR:?run this through apelin_project_build}"
: "${APELIN_PROJECT_ROOT:?}" "${APELIN_BOOTSTRAP:?}" "${APELIN_ARCHITECTURE:?}"
: "${APELIN_BUILD_ID:?}" "${TMPDIR:?}"
: "${APELIN_PREFIX?}" # 有条目、roothide 下为空
stage="$(mktemp -d "${TMPDIR:?}stage.XXXXXX")"
work="$(mktemp -d "${TMPDIR:?}work.XXXXXX")"
trap 'rm -rf -- "${stage:?}" "${work:?}"' EXIT

cd "${APELIN_PROJECT_ROOT:?}"

# clang/ld 是真实路径下的工具链，不参与 roothide 的路径重写：
# 扩展支持文件要用真实绝对路径，从 clang 自己的位置推出来。
clang_bin="$(command -v clang)"
case "$clang_bin" in
  */usr/lib/apelin/toolchains/*) jbroot="${clang_bin%%/usr/lib/apelin/toolchains/*}" ;;
  *) jbroot="" ;;
esac
DEV="$jbroot/usr/share/apelin/development"
TWEAK_INC="$DEV/wiki.qaq.apelin.dev.tweak/support/include"
TWEAK_LIB="$DEV/wiki.qaq.apelin.dev.tweak/support/lib/${APELIN_BOOTSTRAP:?}"
PREF_STUB="$DEV/wiki.qaq.apelin.dev.preferences/support/stubs"
if [ ! -f "$TWEAK_INC/substrate.h" ]; then
  echo "missing substrate.h under $DEV" >&2
  exit 1
fi

case "${APELIN_BOOTSTRAP:?}" in
  roothide) ARCHS="arm64e"; BOOT_DEF="-DAPELIN_BOOTSTRAP_ROOTHIDE=1" ;;
  rootless) ARCHS="arm64 arm64e"; BOOT_DEF="-DAPELIN_BOOTSTRAP_ROOTLESS=1" ;;
  *) echo "unknown bootstrap: ${APELIN_BOOTSTRAP:?}" >&2; exit 1 ;;
esac

OPT="-O0 -g"
if [ "${APELIN_CONFIGURATION:-debug}" = "release" ]; then OPT="-O2"; fi

COMMON="-fobjc-arc -fvisibility=hidden -Werror=unguarded-availability-new \
 -Wno-deprecated-declarations -Wno-unused-parameter $OPT \
 $BOOT_DEF -DAPELIN_PACKAGE_ID=\"com.ft.navtranslate.pro\" \
 -DAPELIN_BUILD_ID=\"${APELIN_BUILD_ID:?}\""

TWEAK_SRC="Sources/Tweak.m FTConfig.m FTEngine.m FTTranslator.m FTPanelView.m"
PREFS_SRC="prefs/FTRootListController.m prefs/FTAppListController.m"

echo "== 编译 tweak（$ARCHS）"
tweak_outs=""
for a in $ARCHS; do
  out="$work/FTNavTranslate-$a"
  # shellcheck disable=SC2086
  clang -arch "$a" -dynamiclib $COMMON \
    -I. -I"$TWEAK_INC" \
    -framework Foundation -framework UIKit -framework AVFoundation \
    -framework AudioToolbox -framework QuartzCore -framework CoreGraphics \
    -L"$TWEAK_LIB" -lsubstrate \
    -install_name "@loader_path/.jbroot/Library/MobileSubstrate/DynamicLibraries/FTNavTranslate.dylib" \
    -o "$out" $TWEAK_SRC
  tweak_outs="$tweak_outs $out"
done
# shellcheck disable=SC2086
lipo -create $tweak_outs -output "$work/FTNavTranslate.dylib"
ldid -S "$work/FTNavTranslate.dylib"

echo "== 编译设置面板（$ARCHS）"
prefs_outs=""
for a in $ARCHS; do
  out="$work/FTNavTranslatePrefs-$a"
  # -I prefs 在前：仓库自带最小 Preferences 头，链接用 Apelin 提供的 stub
  # shellcheck disable=SC2086
  clang -arch "$a" -bundle $COMMON \
    -Iprefs -I. \
    -framework Foundation -framework UIKit -framework CoreFoundation \
    -F"$PREF_STUB" -framework Preferences \
    -Wl,-install_name,/Library/PreferenceBundles/FTNavTranslatePrefs.bundle/FTNavTranslatePrefs \
    -o "$out" $PREFS_SRC
  prefs_outs="$prefs_outs $out"
done
# shellcheck disable=SC2086
lipo -create $prefs_outs -output "$work/FTNavTranslatePrefs"
ldid -S "$work/FTNavTranslatePrefs"

echo "== 组装包"
root="${stage:?}"
dl="$root$APELIN_PREFIX/Library/MobileSubstrate/DynamicLibraries"
bundle="$root$APELIN_PREFIX/Library/PreferenceBundles/FTNavTranslatePrefs.bundle"
pl="$root$APELIN_PREFIX/Library/PreferenceLoader/Preferences"
mkdir -p "$dl" "$bundle" "$pl"

install -m 0755 "$work/FTNavTranslate.dylib" "$dl/FTNavTranslate.dylib"
install -m 0644 FTNavTranslate.plist "$dl/FTNavTranslate.plist"

install -m 0755 "$work/FTNavTranslatePrefs" "$bundle/FTNavTranslatePrefs"
install -m 0644 prefs/Resources/Root.plist "$bundle/Root.plist"
install -m 0644 prefs/Resources/FTAppListController.plist "$bundle/FTAppListController.plist"
install -m 0644 prefs/Resources/icon.png "$bundle/icon.png"

cat > "$bundle/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>zh_CN</string>
	<key>CFBundleExecutable</key>
	<string>FTNavTranslatePrefs</string>
	<key>CFBundleIdentifier</key>
	<string>com.ft.navtranslate.pro.prefs</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>FTNavTranslatePrefs</string>
	<key>CFBundlePackageType</key>
	<string>BNDL</string>
	<key>CFBundleShortVersionString</key>
	<string>2.8.0</string>
	<key>CFBundleVersion</key>
	<string>2.8.0</string>
</dict>
</plist>
PLIST
chmod 0644 "$bundle/Info.plist"

install -m 0644 layout/Library/PreferenceLoader/Preferences/FTNavTranslate.plist \
  "$pl/FTNavTranslate.plist"

mkdir -p "${stage:?}/DEBIAN"
# control 来自仓库，架构按本次目标改写
awk -v arch="${APELIN_ARCHITECTURE:?}" '/^Architecture:/{next} {print} END{print "Architecture: " arch}' control \
  > "$stage/DEBIAN/control"
chmod 0644 "$stage/DEBIAN/control"

echo "== 打包"
dpkg-deb -b --root-owner-group "${stage:?}" "${APELIN_PACKAGE_DIR:?}/"
