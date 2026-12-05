TARGET := iphone:clang:latest:15.0
ARCHS := arm64 arm64e
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = FTTranslate
FTTranslate_FILES = Tweak.xm FTConfig.m FTEngine.m FTTranslator.m FTPanelView.m
FTTranslate_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
FTTranslate_FRAMEWORKS = UIKit Foundation AVFoundation AudioToolbox

SUBPROJECTS += prefs

include $(THEOS_MAKE_PATH)/tweak.mk
