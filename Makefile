export THEOS_PACKAGE_SCHEME = roothide

TARGET = iphone:latest:15.0
ARCHS = arm64

INSTALL_TARGET_PROCESSES = locationd

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = GeoShim
GeoShim_FILES = Tweak.x GSConfig.m GSLocationFactory.m
GeoShim_CFLAGS = -fobjc-arc -Wall
GeoShim_FRAMEWORKS = CoreLocation Foundation
GeoShim_LIBRARIES = sandy

GeoShim_CFLAGS += -DGS_IDENTIFIER='@"xyz.regulad.geoshim"'

ifneq ($(FINALPACKAGE),1)
GeoShim_CFLAGS += -DGEOSHIM_DEBUG=1
endif

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += cli
SUBPROJECTS += prefs
include $(THEOS_MAKE_PATH)/aggregate.mk
