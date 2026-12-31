TARGET = iphone:clang:latest:14.0
ARCHS = arm64 arm64e

# 打包方案：make package SCHEME=roothide / SCHEME=rootless
ifeq ($(SCHEME),roothide)
    export THEOS_PACKAGE_SCHEME = roothide
else ifeq ($(SCHEME),rootless)
    export THEOS_PACKAGE_SCHEME = rootless
endif

ifeq ($(GITHUB_ACTIONS),true)
    export FINALPACKAGE = 1
    export DEBUG = 0
endif

export THEOS_STRICT_LOGOS = 0
export ERROR_ON_WARNINGS = 0
export LOGOS_DEFAULT_GENERATOR = internal

INSTALL_TARGET_PROCESSES = EQHexinFee

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = THSX

# shared/ 由 tools/sync 复制到本目录的 Shared/，功能代码只有一份
THSX_FILES = Tweak.xm THSXDiag.m THSXPanel.m THSXHome.m THSXDetailProbe.m \
             Shared/THSXCore.m Shared/THSXTab.m Shared/THSXTools.m Shared/THSXStockBar.m Shared/THSXHQ.m Shared/THSXWeb.m Shared/THSXSpeed.m Shared/THSXGroupDrawer.m
THSX_CFLAGS = -fobjc-arc -w -DTHSX_DIAG=1 -IShared
THSX_FRAMEWORKS = UIKit Foundation QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk