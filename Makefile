export THEOS_PACKAGE_DIR = build
ARCHS = arm64 arm64e
TARGET := iphone:clang:16.5:15.0
THEOS_PACKAGE_SCHEME ?= rootless
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ZiJiuShenQi
ZiJiuShenQi_FILES = ZiJiuShenQi.m
ZiJiuShenQi_CFLAGS = -fobjc-arc -O2 -Wno-deprecated-declarations
ZiJiuShenQi_FRAMEWORKS = Foundation UIKit
ZiJiuShenQi_LDFLAGS = -Wl,-fixup_chains -Wl,-undefined,dynamic_lookup

BUNDLE_NAME = ZiJiuShenQiPrefs
ZiJiuShenQiPrefs_BUNDLE_EXTENSION = bundle
ZiJiuShenQiPrefs_FILES = ZiJiuShenQiPrefs.m
ZiJiuShenQiPrefs_RESOURCE_DIRS = PrefsResources
ZiJiuShenQiPrefs_CFLAGS = -fobjc-arc -O2 -Wno-deprecated-declarations
ZiJiuShenQiPrefs_FRAMEWORKS = Foundation UIKit
ZiJiuShenQiPrefs_INSTALL_PATH = /Library/PreferenceBundles
ZiJiuShenQiPrefs_LDFLAGS = -Wl,-fixup_chains -Wl,-undefined,dynamic_lookup

include $(THEOS_MAKE_PATH)/bundle.mk
include $(THEOS_MAKE_PATH)/tweak.mk
