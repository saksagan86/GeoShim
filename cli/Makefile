TARGET = iphone:latest:15.0
ARCHS = arm64

include $(THEOS)/makefiles/common.mk

TOOL_NAME = geoshim
geoshim_FILES = main.m
geoshim_CFLAGS = -fobjc-arc -Wall -I..
geoshim_FRAMEWORKS = Foundation CoreLocation
geoshim_INSTALL_PATH = /usr/local/bin

geoshim_CODESIGN_FLAGS = -Sentitlements.plist

geoshim_CFLAGS += -DGS_IDENTIFIER='@"xyz.regulad.geoshim"'

ifeq ($(GEOSHIM_DEBUG),1)
geoshim_CFLAGS += -DGEOSHIM_DEBUG=1
endif

include $(THEOS_MAKE_PATH)/tool.mk
