#import <Foundation/Foundation.h>
#ifdef __cplusplus
extern "C" {
#endif
void SBXProbeLog(NSString *tag, NSString *message);
NSString *SBXProbeCopyAll(void);
void SBXProbeClear(void);
#ifdef __cplusplus
}
#endif
