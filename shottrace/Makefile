export THEOS_PACKAGE_SCHEME = roothide

TARGET = iphone:clang:16.5:15.0
ARCHS = arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ShotTrace
ShotTrace_FILES = Tweak.m
ShotTrace_CFLAGS = -fobjc-arc -Wall -Wextra
ShotTrace_FRAMEWORKS = Foundation

include $(THEOS_MAKE_PATH)/tweak.mk
