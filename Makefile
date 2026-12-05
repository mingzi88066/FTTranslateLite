TARGET := iphone:clang:latest:15.0
ARCHS := arm64 arm64e
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

# ---- 主 tweak ----
TWEAK_NAME = FTTranslate
FTTranslate_FILES = Tweak.xm FTConfig.m FTEngine.m FTTranslator.m FTPanelView.m
FTTranslate_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
FTTranslate_FRAMEWORKS = UIKit Foundation AVFoundation AudioToolbox
include $(THEOS_MAKE_PATH)/tweak.mk

# ---- 设置面板 bundle ----
BUNDLE_NAME = FTTranslatePrefs
FTTranslatePrefs_FILES = prefs/FTRootListController.m
FTTranslatePrefs_INSTALL_PATH = /Library/PreferenceBundles
FTTranslatePrefs_FRAMEWORKS = UIKit
FTTranslatePrefs_PRIVATE_FRAMEWORKS = Preferences
FTTranslatePrefs_CFLAGS = -fobjc-arc
FTTranslatePrefs_RESOURCE_DIRS = prefs/Resources
include $(THEOS_MAKE_PATH)/bundle.mk

# ---- 聚合打包（把 tweak 与 bundle 一起打进同一个 deb）----
include $(THEOS)/makefiles/aggregate.mk
