# SystemX 逆向源码工程（Theos aggregate）
# 目标：RootHide arm64e（原包为 arm64+arm64e fat；如需 fat 把 ARCHS 改回 arm64 arm64e）
export ARCHS = arm64e
export TARGET = iphone:clang:latest:16.0
export THEOS_PACKAGE_SCHEME = roothide
include $(THEOS)/makefiles/common.mk
SUBPROJECTS += SystemBox SystemBoxClockGlass SystemBoxClockGlassBackboardd SystemBoxLiquidGlassDockBackboardd SystemBoxPrefs
include $(THEOS_MAKE_PATH)/aggregate.mk
