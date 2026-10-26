export THEOS_PACKAGE_SCHEME = roothide

TARGET = iphone:clang:16.5:15.0
# Match the installed, working GeoShim Mach-O subtype.
ARCHS = arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ShotTrace
# Temporary load-only probe; Tweak.m remains untouched for later diagnostics.
ShotTrace_FILES = Probe.m
ShotTrace_CFLAGS = -fobjc-arc -Wall -Wextra
ShotTrace_FRAMEWORKS = Foundation
ShotTrace_LDFLAGS += -Wl,-dead_strip_dylibs

include $(THEOS_MAKE_PATH)/tweak.mk
