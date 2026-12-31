include $(THEOS)/makefiles/common.mk
TWEAK_NAME = SystemBox
# CI 以 build.sh 为准(Intel 免 brew);此 Makefile 仅作 Theos 参考,
# RingVolume.m 含 C++ @catch(...),Theos 构建需按 ObjC++ 编译
$(TWEAK_NAME)_FILES = Tweak.x RingVolume.m RingVolumeRingerSliderView.m OledKeyboard.m SafariDownloadClear.m AutoLockSchedule.m ../vendor/fishhook/fishhook.c
$(TWEAK_NAME)_CFLAGS = -fobjc-arc -I../vendor/include -I../vendor -include ../vendor/include/compat.h
$(TWEAK_NAME)_FRAMEWORKS = UIKit QuartzCore CoreGraphics CoreImage CoreMotion Photos PhotosUI AudioToolbox

include $(THEOS_MAKE_PATH)/tweak.mk
