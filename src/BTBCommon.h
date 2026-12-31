/*
 * BTBCommon.h —— 公共定义：规则枚举、运行时配置、日志
 */
#import <Foundation/Foundation.h>
#include "btb_proto.h"

typedef NS_ENUM(NSInteger, BTBRule) {
    BTBRuleNone = 0,
    /* JSON 改写 */
    BTBRuleSyncConfig,        /* /c/s/sync            云端配置 */
    BTBRuleProfile,           /* /c/u/user/profile    我的页面 */
    BTBRuleForumGuide,        /* /c/f/forum/forumGuide 进吧搜索填充词 */
    BTBRuleFrsBottom,         /* /c/f/frs/frsBottom   吧内底楼活动 */
    BTBRuleSidebarHome,       /* /c/f/sidebar/home    侧边抽屉 */
    /* 直接本地应答，不发请求 */
    BTBRuleBlockJSON,         /* reject_dict(200)     {} */
    BTBRuleMockStartPage,     /* 搜索热榜 mock        {"no":0,"error":"success"} */
    BTBRuleBlockHost,         /* 180.76.76.200 空响应 */
    /* protobuf 改写 */
    BTBRuleProtoFrsPage,      /* /c/f/frs/page */
    BTBRuleProtoGetFeedAd,    /* /c/f/ad/getFeedAd */
    BTBRuleProtoAdBid,        /* /c/b/ad/adBid */
    BTBRuleProtoPbPageOld,    /* /c/f/pb/page cmd=302001 */
    BTBRuleProtoPbPageList,   /* /c/f/pb/page cmd=309751 */
    BTBRuleProtoPersonalized, /* /c/f/excellent/personalized */
    BTBRuleProtoThreadList,   /* /c/f/frs/threadlist */
    BTBRuleProtoGeneralTab,   /* /c/f/frs/generalTabList */
};

/* 运行时配置（读 /var/mobile/Library/Preferences/com.ps.baidutbad.plist） */
extern BOOL BTBEnabled;           /* 总开关，默认 YES */
extern BOOL BTBFilterVideoThread; /* 拦截推荐页视频帖，默认 YES（同 Loon 参数默认 true） */
extern BOOL BTBDebugLog;          /* 详细日志，默认 NO */
extern BOOL BTBLogAll;            /* 全量日志（正式版默认 NO，plist 里 LogAll 打开才写） */
extern BOOL BTBHideVideoTab;      /* 去掉底栏「视频」并重排，默认 YES */
extern BOOL BTBSlimPersonal;      /* 「我的」页只留三个入口 + 去创作中心胶囊，默认 YES */

void BTBLoadConfig(void);
/* UI 侧改造（BTBTabs.m / BTBPersonal.m） */
void BTBInstallTabHooks(void);
void BTBInstallMyPageHooks(void);
void BTBInstallMsgHooks(void);
void BTBInstallAdSettingHooks(void);
/* 「设置→广告设置→超级会员去广告」的真实开关状态（默认开，可开可关，持久化在 App 的 NSUserDefaults） */
BOOL BTBCloseADOn(void);
void BTBSetCloseADOn(BOOL on);
BOOL BTBCloseADRuleAllowed(BTBRule rule);
void BTBMyEnsureForTab(void);
/* 实际写入的日志路径（沙盒里可能落到 /var/tmp 或 App 容器 tmp） */
NSString *BTBLogPathNow(void);
void BTBLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
void BTBLogAlways(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
/* 启动那一行，永远写（只一行，用于确认版本/进程） */
void BTBLogBoot(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
/* 每个进程前 N 条事件无论开关都写，便于装机后确认是否真的拦到了请求 */
void BTBLogEvent(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);

/* profile 接口（/c/u/user/profile）里抓到的关注/粉丝/吧数字；页面拿到后自己刷新 */
NSDictionary *BTBProfileCountsCached(void);
void BTBProfileCountsMerge(NSDictionary *d);
extern NSString *const BTBProfileCountsReadyNotification;

/* 规则匹配 */
BTBRule BTBRuleForURL(NSURL *url);

/* 本地直接应答的响应体；返回 nil 表示需要真正走网络 */
NSData *BTBCannedBodyForRule(BTBRule rule);

/* 响应体改写；返回 nil 表示原样放行 */
NSData *BTBRewriteBodyForRule(BTBRule rule, NSData *body, NSURL *url);
