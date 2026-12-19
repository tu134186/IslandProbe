# 目标平台：iOS，iPhoneOS16.5 SDK，最低部署 iOS 15.0
export TARGET = iphone:clang:16.5:15.0

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = IslandProbe
IslandProbe_FILES = Tweak.xm
IslandProbe_CFLAGS = -fobjc-arc -Wno-deprecated-declarations

include $(THEOS_MAKE_PATH)/tweak.mk
