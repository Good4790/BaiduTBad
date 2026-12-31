#import "BTBProtocol.h"
#import "BTBCommon.h"
#import <objc/runtime.h>
#include <unistd.h>

BOOL BTBShouldBypassInjection = NO;

#ifndef BTB_VERSION_STR
#define BTB_VERSION_STR "1.0.0"
#endif

#pragma mark - swizzle 工具

static void BTBSwizzle(Class cls, SEL orig, SEL repl, BOOL isClass) {
    Method m1 = isClass ? class_getClassMethod(cls, orig) : class_getInstanceMethod(cls, orig);
    Method m2 = isClass ? class_getClassMethod(cls, repl) : class_getInstanceMethod(cls, repl);
    if (m1 && m2) {
        method_exchangeImplementations(m1, m2);
    } else {
        BTBLogAlways(@"[hook] swizzle 失败 %@ (原方法=%d 替换方法=%d isClass=%d)",
                     NSStringFromSelector(orig), m1 != NULL, m2 != NULL, (int)isClass);
    }
}

/* 把 BTBProtocol 塞进配置的 protocolClasses，NSURLSession 才会走我们的 URLProtocol */
static NSURLSessionConfiguration *BTBInjectConfig(NSURLSessionConfiguration *cfg) {
    if (!cfg || BTBShouldBypassInjection) return cfg;
    @try {
        NSArray *pc = cfg.protocolClasses;
        if ([pc containsObject:[BTBProtocol class]]) return cfg;

        NSMutableArray *np = [NSMutableArray arrayWithObject:[BTBProtocol class]];
        if (pc.count) [np addObjectsFromArray:pc];

        NSURLSessionConfiguration *copy = nil;
        @try {
            copy = [cfg copy];
            copy.protocolClasses = np;
            return copy;
        } @catch (NSException *e1) {
            /* 副本不可写：退回直接改原对象（调用方每次新建配置，改回无副作用） */
            cfg.protocolClasses = np;
            return cfg;
        }
    } @catch (NSException *e) {
        BTBLogAlways(@"[hook] 注入协议类失败：%@", e.reason);
        return cfg;
    }
}

#pragma mark - NSURLSession 钩子

@interface NSURLSession (BaiduTBad)
@end

@implementation NSURLSession (BaiduTBad)

+ (NSURLSession *)btb_sessionWithConfiguration:(NSURLSessionConfiguration *)configuration
                                      delegate:(id<NSURLSessionDelegate>)delegate
                                 delegateQueue:(NSOperationQueue *)queue {
    NSURLSessionConfiguration *cfg = BTBInjectConfig(configuration);
    return [self btb_sessionWithConfiguration:cfg delegate:delegate delegateQueue:queue];
}

- (instancetype)btb_initWithConfiguration:(NSURLSessionConfiguration *)configuration
                                 delegate:(id<NSURLSessionDelegate>)delegate
                            delegateQueue:(NSOperationQueue *)queue {
    NSURLSessionConfiguration *cfg = BTBInjectConfig(configuration);
    return [self btb_initWithConfiguration:cfg delegate:delegate delegateQueue:queue];
}

+ (NSURLSession *)btb_sharedSession {
    if (BTBShouldBypassInjection) return [self btb_sharedSession];
    /* 刻意不用 dispatch_once + block：arm64e 上自建 block 当对象交给系统有 isa 认证风险 */
    static NSURLSession *sess = nil;
    @synchronized ([NSURLSession class]) {
        if (!sess) {
            NSURLSessionConfiguration *cfg =
                BTBInjectConfig([NSURLSessionConfiguration defaultSessionConfiguration]);
            sess = [NSURLSession sessionWithConfiguration:cfg];
        }
    }
    return sess;
}

@end

#pragma mark - 入口

__attribute__((constructor)) static void BTBInit(void) {
    @autoreleasepool {
        BTBLoadConfig();
        BTBLogAlways(@"BaiduTBad %s 载入 pid=%d enabled=%d video=%d debug=%d bundle=%@ log=%@",
                     BTB_VERSION_STR, (int)getpid(),
                     BTBEnabled ? 1 : 0, BTBFilterVideoThread ? 1 : 0, BTBDebugLog ? 1 : 0,
                     [[NSBundle mainBundle] bundleIdentifier], BTBLogPathNow());
        /* 同时打到系统日志：用户抓 syslog / Console 时也能看到载入与日志路径 */
        NSLog(@"[BaiduTBad] v%s loaded pid=%d log=%@", BTB_VERSION_STR, (int)getpid(),
              BTBLogPathNow() ?: @"(none)");
        if (!BTBEnabled) return;

        BTBSwizzle([NSURLSession class],
                   @selector(sessionWithConfiguration:delegate:delegateQueue:),
                   @selector(btb_sessionWithConfiguration:delegate:delegateQueue:), YES);
        BTBSwizzle([NSURLSession class],
                   @selector(initWithConfiguration:delegate:delegateQueue:),
                   @selector(btb_initWithConfiguration:delegate:delegateQueue:), NO);
        BTBSwizzle([NSURLSession class],
                   @selector(sharedSession),
                   @selector(btb_sharedSession), YES);

        /* NSURLConnection 走全局注册；NSURLSession 走上面的配置注入 */
        [NSURLProtocol registerClass:[BTBProtocol class]];

        /* 类存在性自检：真机日志里一眼能看出「哪条路径的宿主类不在这版里」 */
        {
            NSArray *probe = @[@"TBCTabBarController", @"BBATabBarController", @"BBAMultiTabBar",
                               @"BBAMultiTabItemView", @"TBCTabBar",
                               @"TBCDynamicPersonalViewController", @"TBCRebornPersonalHomeViewController",
                               @"TBCRebornPersonalTabController", @"TBCDynamicPersonalFunctionsView",
                               @"TBCLegoTableViewController", @"TBCLegoIDL", @"TBCLegoBaseCardItem"];
            NSMutableArray *exist = [NSMutableArray array];
            NSMutableArray *missing = [NSMutableArray array];
            for (NSString *nm in probe) {
                if (NSClassFromString(nm)) [exist addObject:nm]; else [missing addObject:nm];
            }
            BTBLogAlways(@"[check] 存在：%@", [exist componentsJoinedByString:@","]);
            BTBLogAlways(@"[check] 缺失：%@", [missing componentsJoinedByString:@","]);
        }

        /* UI 侧：底栏去视频 Tab、我的页整形 */
        BTBInstallTabHooks();
        BTBInstallPersonalHooks();
        BTBPPInstallClassHooks();
        BTBInstallMyPageHooks();
        BTBInstallMsgHooks();
        BTBInstallAdSettingHooks();
    }
}
