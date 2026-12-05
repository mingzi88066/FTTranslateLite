TARGET := iphone:clang:latest:15.0
ARCHS := arm64 arm64e
INSTALL_TARGET_PROCESSES = SpringBoard

# 必须在 include common.mk 之前定义：aggregate.mk 用 := 立即展开 SUBPROJECTS
SUBPROJECTS = prefs

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = FTTranslate
FTTranslate_FILES = Tweak.xm FTConfig.m FTEngine.m FTTranslator.m FTPanelView.m
FTTranslate_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
FTTranslate_FRAMEWORKS = UIKit Foundation AVFoundation AudioToolbox

include $(THEOS_MAKE_PATH)/tweak.mk
