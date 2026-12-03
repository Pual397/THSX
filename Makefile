TARGET = iphone:clang:latest:14.0
ARCHS = arm64 arm64e

# 打包方案：make package SCHEME=roothide / SCHEME=rootless
ifeq ($(SCHEME),roothide)
    export THEOS_PACKAGE_SCHEME = roothide
else ifeq ($(SCHEME),rootless)
    export THEOS_PACKAGE_SCHEME = rootless
endif

# CI 里不需要交互，直接出正式包
ifeq ($(GITHUB_ACTIONS),true)
    export FINALPACKAGE = 1
    export DEBUG = 0
endif

export THEOS_STRICT_LOGOS = 0
export ERROR_ON_WARNINGS = 0
export LOGOS_DEFAULT_GENERATOR = internal

# 装完自动重启的目标进程名
INSTALL_TARGET_PROCESSES = EQHexinFee

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = THSX

THSX_FILES = Tweak.xm THSXDiag.m THSXPanel.m THSXHome.m THSXTools.m THSXHQ.m THSXStockBar.m
THSX_CFLAGS = -fobjc-arc -w
THSX_FRAMEWORKS = UIKit Foundation QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk
