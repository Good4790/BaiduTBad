/*
 * BTBProtocol.h
 */
#import <Foundation/Foundation.h>

@interface BTBProtocol : NSURLProtocol
@end

/* 由 BTBHooks.m 控制：创建内部会话时置 YES，避免自我拦截 */
extern BOOL BTBShouldBypassInjection;
