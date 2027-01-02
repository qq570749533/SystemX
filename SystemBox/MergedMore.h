// 系统军刀并入更多项:门控与 swizzle 工具导出,供 MergedMore.m /
// MergedMore2.m / MergedMore3.m 共用。私有类一律 objc_getClass /
// NSClassFromString 动态查找,禁止直接引用私有类符号;非 UIKit 框架
// 不硬链(AVKit/AVFoundation/AudioToolbox 用 dlopen + objc_getClass)。
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

#ifndef SYSTEMBOX_MERGEDMORE_H
#define SYSTEMBOX_MERGEDMORE_H

// 默认开:文件直读 com.systembox 偏好(jbroot 扫描同 MergedTen.m 的
// MTReloadGates 写法),缺键=开;文件读不到时读单键 notify gate
// com.systembox.gate.<key>,state==1 才关(state==2 为显式开,0 为未发布)。
BOOL MMOn(NSString *key);
// 默认关:文件可读时缺键=关、显式 true 才开;文件读不到时读单键 notify
// gate,state==2 才开。
BOOL MMOnDefaultOff(NSString *key);
// 数值偏好(缺键=0),读最近一次 reload 快照。
double MMNumber(NSString *key);
double MMNumberOr(NSString *key, double fallback);
// 幂等:reload 门控 + 注册 Darwin 通知 com.systembox.prefschanged,
// 通知到达时 reload 并回调本文件 MMInstallAll 与下面两个可选回调
// (弱符号,存在才调)。首次调用还会异步补一次 install,供
// MergedMore2/3 无独立 ctor 时也能装上;各 install 须自行幂等。
void MMGateInit(void);
void SBXSetInstallCallback(void (*cb)(void));
extern BOOL mmAutoScrollOn;
extern BOOL mmMoreLinesOn;
void MMInstallMergedMore(void);
// 强制重读偏好文件/notify gate 并清缓存(防通知丢失后缓存锁死)。
void MMGateReload(void);
// own 方法换 IMP,继承方法 class_addMethod 覆盖,不碰父类(仿
// MergedTen.m MTInstall)。origOut 非空且为空时写入原 IMP(继承时为
// 父类 IMP);已装同一 IMP 时直接返回 YES 且不覆盖 origOut。
BOOL MMSwizzle(Class cls, SEL sel, IMP imp, IMP *origOut);
// 新增方法(已存在同名 own 方法且 IMP 不同则不覆盖,返回 NO)。
BOOL MMAddMethod(Class cls, SEL sel, IMP imp, const char *types);
// 主 bundle 标识,取不到返回空串。
NSString *MMBundleID(void);
// 进程守卫:微信族(含 appex 前缀 com.tencent.xin.)/阻断族
// (QQ com.tencent.mqq.、抖音 Aweme/Ame/musically 及前缀)。
BOOL SBXIsWeChatFamily(void);
BOOL SBXIsBlockedFamily(void);
BOOL SBXIsGuardedFamily(void);
// 只读单键 notify gate com.systembox.gate.<key>(1=关 2=开
// 0=未发布走默认),零文件扫描/零 CFPreferences 同步。
BOOL SBXGateStateOn(NSString *key, BOOL defaultOn);

// 可选回调:MergedMore2.m / MergedMore3.m 若提供同名强符号函数,
// prefschanged 与首次 MMGateInit 后会被调用(须幂等)。
extern void MMInstallMore2(void) __attribute__((weak));
extern void MMInstallMore3(void) __attribute__((weak));
void MMInstallBatch1(void); void MMInstallBatch1Ctor(void);
void MMInstallBatch2(void); void MMInstallBatch2Ctor(void);
void MMInstallBatch3(void); void MMInstallBatch3Ctor(void);
void MMInstallBatch4(void); void MMInstallBatch4Ctor(void);
void MMInstallBatch5A(void);
void MMInstallBatch5B(void);
void MMInstallBatch5C(void);
void MMInstallBatch5D(void);
void MMInstallBatch5E(void);
void MMInstallBatch5F(void);
void MMInstallBatch5G(void);
void MMInstallBatch5H(void);
void MMInstallBatch5I(void);

#endif
