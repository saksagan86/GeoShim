export THEOS_PACKAGE_SCHEME = roothide

TARGET = iphone:clang:16.5:15.0
# The Cheapshot executable is arm64; match the working GeoShim slice.
# iphoneos-arm64e is the RootHide package architecture, not this Mach-O slice.
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ShotTrace
ShotTrace_FILES = Tweak.m
ShotTrace_CFLAGS = -fobjc-arc -Wall -Wextra
ShotTrace_FRAMEWORKS = Foundation

include $(THEOS_MAKE_PATH)/tweak.mk
