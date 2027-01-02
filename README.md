# 系统增强（SystemX）com.systembox 1.0

iOS 16 越狱插件（RootHide arm64e），逆向重构并持续精简/合并扩展功能。
标识 `com.systembox`(旧 `com.wkk.systembox` 已 Conflicts/Replaces,postinst 迁移旧偏好),Name「系统增强」,无 Author,Maintainer「系统增强」;设置首页 8 分类平铺无二级
（主 dylib 与设置页有防篡改校验）。

## 结构
- `SystemBox/Tweak.x` 主插件：SpringBoard/Preferences/相册核心功能、
  亮度三滑条、PiP、5Gᴀ、内部存储等
- `SystemBox/RingVolume.m` + `RingVolumeRingerSliderView.m` 铃声音量
- 拆分第二阶段（按注入进程拆 12 个 dylib，同进程功能不重叠）：
  `SystemBox` 只注入 SpringBoard；`SystemBoxApps` 只 UIKit/TextInput
  （键盘/OLED/LeftPan/BoardSwipe/KeyBar/通用项，微信/QQ/抖音族不装）；
  `SystemBoxWeChat` 只微信（静音五 C 函数+WXNoInterrupt）；
  `SystemBoxTikTok` 只 musically 去创建按钮；`SystemBoxCamera` 只相机；
  `SystemBoxPhotos` 只相册；`SystemBoxRecord` 只 replayd；
  第一阶段 `SystemBoxLegacy` 已拆完：`SystemBoxPreferences` 只设置、
  `SystemBoxStore` 只 AppStore+扩展/appstored（Swift 只在此）、
  `SystemBoxSystemApps` 只 Safari/时钟/备忘录/Sileo/MediaRemoteUI 等
  明确系统应用+mobiletimerd、`SystemBoxServices` 只 chronod/
  WidgetRenderer/Siri 服务；`SystemBoxBeam` 只 mediaserverd。
  公共门控核心 `SystemBoxCommon.m` 静态编入每份，
  各 dylib 自有入口 `SystemBoxEntry.m`，偏好域名/key/默认值不变。
  无私有类直接引用、非 UIKit 框架弱链，CI 断言防回归。
- `SystemBox/SafariDownloadClear.m` Safari 下载清除
- `SystemBox/AutoLockSchedule.m` 定时自动锁定（只走 ManagedConfiguration，
  绝不写 `SBDontLockEver=YES`）
- `SystemBoxPrefs/` 设置页（8 个分类平铺首页）
- `vendor/fishhook/` fishhook 源码，`vendor/include/` 兼容头
- `build.sh` + `scripts/pack-deb.sh` CI 打包（USTAR tar、xz、单 arm64e）

## 编译
以 CI 为准：`.github/workflows/build.yml` 在 `macos-15-intel` 上免 brew
运行 `bash build.sh <iPhoneOS16.5.sdk> <logos.pl>`，产物
`com.systembox_1.0_iphoneos-arm64e.deb`。
根目录与子目录 Makefile 仅作 Theos 参考，不是 CI 入口。

## 说明
- 已删除功能不加回；高斯模糊不加回。
- 与原单功能插件冲突：control 已声明 Conflicts/Replaces
  （铃声音量、第三方输入法优先、OLED 键盘、Safari 下载清除、
  定时自动锁定、隐藏系统相簿、5Gᴀ、内部存储设置、FolderPro）。
- 文件夹与桌面页含 FolderPro 移植四项：小组件/文件夹多选拖动、
  展开标题设置（隐藏/自定）、隐藏标题背景、禁 App 资源库（仅桌面进入）。
- 桌面页隐藏桌面搜索图标时，下拉搜索界面的搜索图标/椭圆一并
  隐藏，下拉搜索本身不受影响。
- 未真机验证项以每次交付报告的测试清单为准。
