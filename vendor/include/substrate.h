#ifndef SUBSTRATE_H
#define SUBSTRATE_H
#include <objc/runtime.h>
#include <objc/message.h>
#ifdef __cplusplus
extern "C" {
#endif
void MSHookMessageEx(Class _class, SEL sel, IMP imp, IMP *result);
void MSHookFunction(void *symbol, void *replace, void **result);
#ifdef __cplusplus
}
#endif
#endif
