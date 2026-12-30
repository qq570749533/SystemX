# SystemX 逆向源码（com.wkk.systembox）

由 `com.wkk.systembox_1.5-8-23end_iphoneos-arm64e.deb` 逆向整理。
注意：文件名写 1.5-8-23end，但包内 control 实际 Version 为 **1.5-8end**，本工程按包内为准。

## 结构
- `SystemBox/` 主插件（注入 SpringBoard/Preferences/相册/电话/信息），522 个 MSHookMessageEx + 13 个 class_addMethod，183 个被 hook 类
- `SystemBoxClockGlass/` 液态玻璃 SpringBoard 侧（注入 UIKit），56 个 hook，6 个新增类
- `SystemBoxClockGlassBackboardd/` backboardd 侧 CAFilter/Metal 折射（无 substrate，动态解析 MSHookFunction）
- `SystemBoxLiquidGlassDockBackboardd/` Dock 玻璃 backboardd 精简版 + `layout/.../DockGlass.metallib`
- `SystemBoxPrefs/` 设置页，14 类 95 方法，Resources 为原版 plist/图标
- `analysis/` 三份逆向报告、classdump、hook 注册表、偏好键表（179 键）、strings、arm64e 反汇编

## 还原程度（重要）
- 全部源文件 TODO 已清零（grep TODO = 0）：主 Tweak.x 9950 行（522 hook 全合入、
  helper 172/172 展开、19 处 TODO 按 batch5 合入、__const double 常量已从原包
  dylib 读回真值）、ClockGlass.x 755 行、两个 backboardd 705/237 行、
  设置页 SystemBoxPrefs.m 1372 行（batch4 的 112 条已全部合入）。
- 仍为近似/结构级重构并在代码注释标注置信度：个别 selref/classref 名、
  SBXLiveBackdropView specular 几何、Dock metallib shader 系数、Prefs 头像字节、
  applyReason:/uniforms 组装等。未 Theos/真机编译验证，建议先在 CI 编译一次。
- 防篡改校验：主 dylib 与设置页都校验 dpkg status 中 Package/Author/Maintainer/Status，改名/改作者会失效，源码中保留并标注。
- 原版 bug：禁用 App 资源库时桌面下拉搜索失效——源码已修（trailing 页保留+Allowed/Supported 返回 YES，overscroll 仍挡左滑）；其它专注模式下录屏不切勿扰——按原版保留（只判任意专注 isActive），修复需按 mode identifier 判断，见 batch1 第35条，未改。

## 编译
Theos aggregate 工程，默认 RootHide arm64e：
  export THEOS=~/theos
  make package
原包为 arm64+arm64e fat，如需 fat 把根 Makefile 的 ARCHS 改为 `arm64 arm64e`。
未在真机验证编译产物；私有类方法签名按 selector 推断，编译报错处对照报告修正。
