#import "BTBCommon.h"

@interface BTBRewriteMarker : NSObject
@end
@implementation BTBRewriteMarker
@end

BOOL BTBEnabled = YES;
BOOL BTBFilterVideoThread = YES;
BOOL BTBSlimPersonal = YES;
BOOL BTBDebugLog = NO;
BOOL BTBLogAll = NO;
BOOL BTBHideVideoTab = YES;   /* 底栏去「频道」并重排 */

#import <fcntl.h>
#include <unistd.h>
#include <sys/stat.h>
#include <string.h>
#include <stdlib.h>

static NSString *const kBTBPrefsPath =
    @"/var/mobile/Library/Preferences/com.ps.baidutbad.plist";
static const unsigned long long kBTBLogMaxSize = 256 * 1024;

/*
 * 日志落盘（照 AppCacheFree 的做法）：
 * 贴吧是沙盒 App，/var/mobile/Library/Logs 与 /var/tmp 都是整条路径被拒（open = EPERM），
 * 所以按顺序试多个候选路径，取第一个能 open 的；同时**永远在 App 容器 tmp 里再镜像一份**，
 * 保证用户总能拿到日志：容器路径 = <App 容器>/tmp/BaiduTBad.log
 * 写日志用 POSIX fd 只开一次，不再每条都 fileHandleForWritingAtPath（那会在写失败时静默丢行）。
 */
static int  gBTBLogFD = -1;
static int  gBTBMirrorFD = -1;
static char gBTBLogPath[512] = {0};
static char gBTBMirrorPath[512] = {0};
static int  gBTBLogTries = 0;

static BOOL BTBOpenAppend(const char *path, int *outFD, int *outErr) {
    if (!path || !path[0]) return NO;
    char dir[512];
    snprintf(dir, sizeof(dir), "%s", path);
    char *slash = strrchr(dir, '/');
    if (slash) { *slash = 0; mkdir(dir, 0777); }
    int fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0666);
    if (fd < 0) { if (outErr) *outErr = errno; return NO; }
    fchmod(fd, 0666);
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    *outFD = fd;
    if (outErr) *outErr = 0;
    return YES;
}

/* 打开时立刻写一行，保证文件不是空的（用户看到空文件会以为没工作） */
static void BTBWriteRaw(int fd, const char *text) {
    if (fd < 0 || !text) return;
    size_t len = strlen(text);
    while (len > 0) {
        ssize_t n = write(fd, text, len);
        if (n <= 0) break;
        text += n;
        len -= (size_t)n;
    }
}

static void BTBResolveLogFDs(void) {
    if (gBTBLogFD >= 0) return;

    /* 容器内的候选放在最前面：沙盒 App 只有自己容器一定可写。
       之前只取 NSTemporaryDirectory() 一个来源，万一它在这一时刻拿不到值
       （构造期很早），就会四个候选全空，表现成「任何路径都没有日志」。 */
    NSMutableArray *cands = [NSMutableArray array];
    NSString *home = NSHomeDirectory();
    NSString *tmp = NSTemporaryDirectory();
    if (home.length) {
        [cands addObject:[home stringByAppendingPathComponent:@"tmp/BaiduTBad.log"]];
        [cands addObject:[home stringByAppendingPathComponent:@"Documents/BaiduTBad.log"]];
        [cands addObject:[home stringByAppendingPathComponent:@"Library/Caches/BaiduTBad.log"]];
    }
    if (tmp.length) [cands addObject:[tmp stringByAppendingPathComponent:@"BaiduTBad.log"]];
    [cands addObject:@"/var/mobile/Library/Logs/BaiduTBad.log"];
    [cands addObject:@"/var/tmp/BaiduTBad.log"];
    [cands addObject:@"/var/mobile/Library/Caches/BaiduTBad.log"];

    NSMutableString *report = [NSMutableString string];
    int err = 0;
    for (NSString *p in cands) {
        if (![p isKindOfClass:[NSString class]] || !p.length) continue;
        const char *c = [p fileSystemRepresentation];
        if (!c) continue;
        if (BTBOpenAppend(c, &gBTBLogFD, &err)) {
            snprintf(gBTBLogPath, sizeof(gBTBLogPath), "%s", c);
            BTBWriteRaw(gBTBLogFD, "=== BaiduTBad log opened ===\n");
            break;
        }
        [report appendFormat:@" %s(errno=%d)", c, err];
    }

    if (gBTBLogFD >= 0) {
        /* 再开一份容器镜像做冗余（主日志若在 /var 上被清掉还有备份） */
        for (NSString *p in cands) {
            const char *c = [p fileSystemRepresentation];
            if (!c || strcmp(c, gBTBLogPath) == 0) continue;
            if (BTBOpenAppend(c, &gBTBMirrorFD, &err)) {
                snprintf(gBTBMirrorPath, sizeof(gBTBMirrorPath), "%s", c);
                BTBWriteRaw(gBTBMirrorFD, "=== BaiduTBad log (mirror) opened ===\n");
                break;
            }
        }
    } else if (gBTBLogTries < 5) {
        gBTBLogTries++;
        NSLog(@"[BaiduTBad] 日志文件全部打不开：%@", report);
    }
}

static void BTBWriteFD(int fd, NSData *d) {
    if (fd < 0 || d.length == 0) return;
    struct stat st;
    if (fstat(fd, &st) == 0 && (unsigned long long)st.st_size > kBTBLogMaxSize) {
        ftruncate(fd, 0);
        lseek(fd, 0, SEEK_SET);
    }
    const uint8_t *bytes = (const uint8_t *)d.bytes;
    NSUInteger left = d.length;
    while (left > 0) {
        ssize_t n = write(fd, bytes, left);
        if (n <= 0) break;
        bytes += n;
        left -= (NSUInteger)n;
    }
}

static NSString *BTBLogPathString(void) {
    BTBResolveLogFDs();
    return gBTBLogPath[0] ? [NSString stringWithUTF8String:gBTBLogPath] : nil;
}

/* ---------------- 配置 ---------------- */

void BTBLoadConfig(void) {
    NSDictionary *prefs = [NSDictionary dictionaryWithContentsOfFile:kBTBPrefsPath];
    if (![prefs isKindOfClass:[NSDictionary class]]) return;
    if (prefs[@"Enabled"]) BTBEnabled = [prefs[@"Enabled"] boolValue];
    if (prefs[@"FilterVideoThread"]) BTBFilterVideoThread = [prefs[@"FilterVideoThread"] boolValue];
    if (prefs[@"DebugLog"]) BTBDebugLog = [prefs[@"DebugLog"] boolValue];
    if (prefs[@"LogAll"]) BTBLogAll = [prefs[@"LogAll"] boolValue];
    if (prefs[@"HideVideoTab"]) BTBHideVideoTab = [prefs[@"HideVideoTab"] boolValue];
    if (prefs[@"SlimPersonal"]) BTBSlimPersonal = [prefs[@"SlimPersonal"] boolValue];
}

/* ---------------- 日志 ---------------- */

static void BTBWriteLog(NSString *line) {
    BTBResolveLogFDs();
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"MM-dd HH:mm:ss.SSS";
    NSString *full = [NSString stringWithFormat:@"%@ %@\n",
                      [df stringFromDate:[NSDate date]], line];
    NSData *d = [full dataUsingEncoding:NSUTF8StringEncoding];
    @synchronized ([BTBRewriteMarker class]) {
        BTBWriteFD(gBTBLogFD, d);
        BTBWriteFD(gBTBMirrorFD, d);
        /* 文件可能因为沙盒/崩溃来不及取：前 120 条同时打系统日志，
           用户 `log show --predicate 'eventMessage CONTAINS "BaiduTBad"'` 就能看到 */
        static int nsBudget = 120;
        if (nsBudget > 0) {
            nsBudget--;
            NSLog(@"[BaiduTBad] %@", line);
        }
    }
}

void BTBLog(NSString *fmt, ...) {
    if (!BTBDebugLog) return;
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    BTBWriteLog(s);
}

static int gBTBLogBudget = 24;

void BTBLogEvent(NSString *fmt, ...) {
    if (!BTBLogAll) return;
    BOOL write = BTBDebugLog;
    if (!write) {
        @synchronized ([BTBRewriteMarker class]) {
            if (gBTBLogBudget > 0) { gBTBLogBudget--; write = YES; }
        }
    }
    if (!write) return;
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    BTBWriteLog(s);
}

NSString *BTBLogPathNow(void) { return BTBLogPathString(); }

/* 每次启动必定写一行"载入"（version/pid/开关状态），其余全部按 LogAll 开关走 */
void BTBLogBoot(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    BTBWriteLog(s);
}

/* 正式版默认整条日志关闭：只有 plist 里 LogAll=YES 时才写（排障用） */
void BTBLogAlways(NSString *fmt, ...) {
    if (!BTBLogAll) return;
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    BTBWriteLog(s);
}

/* ---------------- 规则匹配 ---------------- */

static BOOL BTBHostMatches(NSString *host, NSString *suffix) {
    if (!host || !suffix) return NO;
    host = host.lowercaseString;
    if ([host isEqualToString:suffix]) return YES;
    return [host hasSuffix:[@"." stringByAppendingString:suffix]];
}

BTBRule BTBRuleForURL(NSURL *url) {
    if (!url) return BTBRuleNone;
    NSString *host = url.host;
    NSString *path = url.path ?: @"";
    NSString *query = url.query ?: @"";
    NSString *full = url.absoluteString ?: @"";

    if ([host isEqualToString:@"180.76.76.200"]) return BTBRuleBlockHost;

    BOOL tieba = BTBHostMatches(host, @"tieba.baidu.com");
    if (!tieba) return BTBRuleNone;

    /* —— 直接拦掉的接口 —— */
    if ([path hasSuffix:@"/c/f/forum/getInterestClassList"]) return BTBRuleBlockJSON;
    if ([path hasSuffix:@"/c/f/search/discover"]) return BTBRuleBlockJSON;
    if ([path hasSuffix:@"/c/f/forum/getForumAlbum"]) return BTBRuleBlockJSON;
    if ([path hasSuffix:@"/c/f/forum/hotforum"]) return BTBRuleBlockJSON;
    if ([path hasSuffix:@"/mo/q/search/startPage"]) return BTBRuleMockStartPage;

    /* —— protobuf 接口 —— */
    if ([path hasSuffix:@"/c/f/frs/page"]) return BTBRuleProtoFrsPage;
    if ([path hasSuffix:@"/c/f/ad/getFeedAd"]) return BTBRuleProtoGetFeedAd;
    if ([path hasSuffix:@"/c/b/ad/adBid"]) return BTBRuleProtoAdBid;
    if ([path hasSuffix:@"/c/f/excellent/personalized"]) return BTBRuleProtoPersonalized;
    if ([path hasSuffix:@"/c/f/frs/threadlist"]) return BTBRuleProtoThreadList;
    if ([path hasSuffix:@"/c/f/frs/generalTabList"]) return BTBRuleProtoGeneralTab;
    if ([path hasSuffix:@"/c/f/pb/page"]) {
        if ([query rangeOfString:@"302001"].location != NSNotFound) return BTBRuleProtoPbPageOld;
        if ([query rangeOfString:@"309751"].location != NSNotFound) return BTBRuleProtoPbPageList;
        if ([full rangeOfString:@"302001"].location != NSNotFound) return BTBRuleProtoPbPageOld;
        if ([full rangeOfString:@"309751"].location != NSNotFound) return BTBRuleProtoPbPageList;
        return BTBRuleNone;   /* 其它 cmd 不处理，同脚本 */
    }

    /* —— JSON 接口 —— */
    if ([path hasSuffix:@"/c/s/sync"]) return BTBRuleSyncConfig;
    if ([path hasSuffix:@"/c/u/user/profile"]) return BTBRuleProfile;
    if ([path hasSuffix:@"/c/f/forum/forumGuide"]) return BTBRuleForumGuide;
    if ([path hasSuffix:@"/c/f/frs/frsBottom"]) return BTBRuleFrsBottom;
    if ([path hasSuffix:@"/c/f/sidebar/home"]) return BTBRuleSidebarHome;

    return BTBRuleNone;
}

NSData *BTBCannedBodyForRule(BTBRule rule) {
    switch (rule) {
        case BTBRuleBlockJSON:
            return [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
        case BTBRuleMockStartPage:
            return [@"{\"no\":0,\"error\":\"success\"}" dataUsingEncoding:NSUTF8StringEncoding];
        case BTBRuleBlockHost:
            return [NSData data];
        default:
            return nil;
    }
}

/* ---------------- JSON 工具 ---------------- */

static NSMutableDictionary *BTBJSONDecodeDict(NSData *data) {
    if (data.length == 0) return nil;
    NSError *err = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data
                                            options:NSJSONReadingMutableContainers
                                              error:&err];
    if ([obj isKindOfClass:[NSMutableDictionary class]]) return obj;
    if ([obj isKindOfClass:[NSDictionary class]]) return [obj mutableCopy];
    return nil;
}

static NSData *BTBJSONEncode(id obj) {
    if (!obj) return nil;
    return [NSJSONSerialization dataWithJSONObject:obj options:0 error:NULL];
}

static void BTBDelKeys(NSMutableDictionary *dict, NSArray<NSString *> *keys) {
    for (NSString *k in keys) [dict removeObjectForKey:k];
}

/* 逐级下钻取 dict；allowCreate=YES 时缺哪级补哪级 */
static NSMutableDictionary *BTBDictAt(NSMutableDictionary *root, NSString *dotted, BOOL allowCreate) {
    if (dotted.length == 0) return root;
    NSArray *parts = [dotted componentsSeparatedByString:@"."];
    NSMutableDictionary *cur = root;
    for (NSString *p in parts) {
        id v = cur[p];
        if (![v isKindOfClass:[NSMutableDictionary class]]) {
            if (!allowCreate) return nil;
            if (v != nil) return nil;      /* 类型不符，不要硬改 */
            NSMutableDictionary *nd = [NSMutableDictionary dictionary];
            cur[p] = nd;
            v = nd;
        }
        cur = v;
    }
    return cur;
}

/* ---------------- sync 配置 ---------------- */

static NSArray<NSString *> *BTBSyncDeleteTopKeys(void) {
    return @[@"activity_switch", @"video_report_config", @"advertisement_config", @"next_start",
             @"push_strategy_new", @"live_activity_guide", @"h5_pop_ups", @"duxiaoman_url",
             @"is_need_remind_live_rooms", @"floating_icon", @"ad_stlog_switch",
             @"first_time_motivate", @"windowStrategyList", @"ad_adsense", @"ad_config",
             @"videoup_guide_pop", @"ad_origin_config_switch", @"needNewUserLead",
             @"h5_pop_ups_config", @"alaTabColor", @"search_guide", @"ad_sdk_priority",
             @"low_version_pop_config", @"ad_num_competition_frs", @"live_new_user_guide_day",
             @"screen_fill_data_result", @"yy_live_tab", @"ad_num_competition_personalize",
             @"complete_apk_url", @"user_activity", @"homepage_guide", @"bottom_bubble_config",
             @"home_screen_ad", @"afSearch_tab", @"recent_client_info", @"video_activity",
             @"namoaixud_url", @"yy_live_config", @"user_growth_task_list",
             @"cloud_control_data_info", @"scheme_whitelist"];
}

static NSArray<NSString *> *BTBSyncDeleteNestedKeys(void) {
    return @[@"pb_banner_funad_cache_strategy", @"pb_comment_asyncafd_cache_strategy",
             @"download_edge_float", @"download_pause_retain_dialog_conf",
             @"download_mobile_dialog_conf", @"download_fake_progress_config_a",
             @"download_fake_progress_config_b"];
}

static NSMutableDictionary *BTBRewriteSync(NSMutableDictionary *root) {
    BTBDelKeys(root, BTBSyncDeleteTopKeys());
    NSMutableDictionary *wl = BTBDictAt(root, @"wl_config", NO);
    if (wl) {
        BTBDelKeys(wl, BTBSyncDeleteNestedKeys());
        wl[@"home_ad_num"] = @0;
        wl[@"frs_ad_num"] = @0;
        wl[@"pb_comment_ad_num"] = @0;
        wl[@"index_bear_density"] = @0;
        wl[@"frs_bear_density"] = @0;
        wl[@"index_bear_first_floor_max"] = @999999999;
        wl[@"index_bear_first_floor_min"] = @999999999;
    }
    /* 只留「推荐」标签 */
    id tabs = root[@"index_tab_info"];
    if ([tabs isKindOfClass:[NSMutableArray class]]) {
        NSMutableArray *keep = [NSMutableArray array];
        for (id t in tabs) {
            if ([t isKindOfClass:[NSDictionary class]] &&
                [[t objectForKey:@"tab_name"] isEqual:@"推荐"]) {
                [keep addObject:t];
            }
        }
        root[@"index_tab_info"] = keep;
    }
    /* 顶栏只留 推荐/侧边栏/关注 */
    id navi = root[@"top_level_navi"];
    if ([navi isKindOfClass:[NSDictionary class]]) {
        NSMutableDictionary *nd = [NSMutableDictionary dictionary];
        for (NSString *k in @[@"推荐", @"侧边栏", @"关注"]) {
            if (navi[k]) nd[k] = navi[k];
        }
        root[@"top_level_navi"] = nd;
    }
    return root;
}

/* ---------------- profile 我的页面 ---------------- */

static NSArray<NSString *> *BTBProfileDeleteKeys(void) {
    return @[@"url_map", @"user_agent_info", @"bubble_info", @"duxiaoman_entry", @"uc_card",
             @"finance_tab", @"vip_banner", @"ala_live_info", @"recom_naws_list",
             @"duxiaoman", @"namoaixud_entry"];
}


/* ---- 「我的」页入口白名单（只留 我的帖子 / 我的收藏 / 浏览历史） ---- */

static NSArray<NSString *> *BTBProfileKeepTitleSeeds(void) {
    return @[@"我的帖子", @"我的贴子", @"我的收藏", @"浏览历史"];
}

static NSArray<NSString *> *BTBProfileDropTitleSeeds(void) {
    return @[@"有钱花", @"度小满", @"游戏中心", @"游戏大厅", @"会员中心", @"我的礼物",
             @"卡包", @"直播", @"话题", @"服务中心", @"免流量", @"更多", @"预约管理",
             @"领话费", @"短故事", @"创作中心"];
}

/* 返回 0/1/2 表示"要保留"的排序位，-1 表示不保留 */
static NSInteger BTBProfileTitleRank(NSString *title) {
    if (![title isKindOfClass:[NSString class]] || title.length == 0) return -1;
    if ([title rangeOfString:@"我的帖子"].location != NSNotFound ||
        [title rangeOfString:@"我的贴子"].location != NSNotFound) return 0;
    if ([title rangeOfString:@"我的收藏"].location != NSNotFound) return 1;
    if ([title rangeOfString:@"浏览历史"].location != NSNotFound) return 2;
    return -1;
}

static NSString *BTBProfileEntryTitle(NSDictionary *d) {
    for (NSString *k in @[@"title", @"name", @"text", @"title_text"]) {
        id v = d[k];
        if ([v isKindOfClass:[NSString class]] && [(NSString *)v length]) return v;
    }
    return nil;
}

static BOOL BTBProfileTitleIn(NSString *title, NSArray<NSString *> *seeds) {
    for (NSString *s in seeds) {
        if ([title rangeOfString:s].location != NSNotFound) return YES;
    }
    return NO;
}

/* 把「我的收藏」的图标/样式字段抄到「我的帖子」，只抄外观、不抄跳转 */
static void BTBProfileCopyStyle(NSMutableDictionary *dst, NSDictionary *src) {
    if (!dst || !src) return;
    for (NSString *k in src) {
        NSString *lk = [k lowercaseString];
        BOOL look = ([lk rangeOfString:@"icon"].location != NSNotFound ||
                     [lk rangeOfString:@"img"].location != NSNotFound ||
                     [lk rangeOfString:@"pic"].location != NSNotFound ||
                     [lk rangeOfString:@"style"].location != NSNotFound ||
                     [lk rangeOfString:@"color"].location != NSNotFound ||
                     [lk rangeOfString:@"corner"].location != NSNotFound);
        BOOL jump = ([lk rangeOfString:@"jump"].location != NSNotFound ||
                     [lk rangeOfString:@"link"].location != NSNotFound ||
                     [lk rangeOfString:@"scheme"].location != NSNotFound ||
                     [lk rangeOfString:@"href"].location != NSNotFound);
        if (look && !jump) dst[k] = src[k];
    }
    BTBLogEvent(@"[profile] 我的帖子样式已对齐我的收藏（抄 %lu 个外观字段）",
                (unsigned long)src.count);
}

/* 过滤"入口数组"：含保留项或黑名单项才动手，避免误伤无关列表 */
static NSMutableArray *BTBProfileFilterEntryArray(NSArray *arr, BOOL *changed) {
    if (![arr isKindOfClass:[NSArray class]] || arr.count == 0) return nil;

    BOOL relevant = NO;
    NSMutableArray *keep = [NSMutableArray array];
    NSDictionary *fav = nil;
    for (id it in arr) {
        if (![it isKindOfClass:[NSDictionary class]]) continue;
        NSString *t = BTBProfileEntryTitle(it);
        if (!t) continue;
        if (BTBProfileTitleIn(t, BTBProfileKeepTitleSeeds()) ||
            BTBProfileTitleIn(t, BTBProfileDropTitleSeeds())) relevant = YES;
        if (BTBProfileTitleRank(t) >= 0) [keep addObject:it];
        if (!fav && [t rangeOfString:@"我的收藏"].location != NSNotFound) fav = it;
    }
    if (!relevant || keep.count == arr.count) return nil;

    /* 按 帖子 → 收藏 → 浏览 排序（手写三桶，避免 block） */
    NSMutableArray *sorted = [NSMutableArray arrayWithCapacity:keep.count];
    for (NSInteger want = 0; want <= 2; want++) {
        for (id it in keep) {
            if (BTBProfileTitleRank(BTBProfileEntryTitle(it)) == want) [sorted addObject:it];
        }
    }
    keep = sorted;

    if (fav) {
        for (id it in keep) {
            if (![it isKindOfClass:[NSMutableDictionary class]]) continue;
            NSString *t = BTBProfileEntryTitle(it);
            if (BTBProfileTitleRank(t) == 0) BTBProfileCopyStyle(it, fav);
        }
    }
    if (changed) *changed = YES;
    return keep;
}

/* 递归扫整棵树：入口数组过滤 + 删创作中心胶囊键 */
static void BTBProfileSweep(id node, int depth, NSUInteger *hits) {
    if (!node || depth > 8 || !hits) return;
    if ([node isKindOfClass:[NSMutableDictionary class]]) {
        NSMutableDictionary *d = (NSMutableDictionary *)node;
        NSMutableArray *dead = nil;
        for (NSString *k in [d allKeys]) {
            NSString *lk = [k lowercaseString];
            BOOL creator = ([lk rangeOfString:@"creator"].location != NSNotFound ||
                            [lk rangeOfString:@"creation"].location != NSNotFound ||
                            [lk rangeOfString:@"create_center"].location != NSNotFound ||
                            [lk rangeOfString:@"writer_center"].location != NSNotFound);
            if (creator) {
                if (!dead) dead = [NSMutableArray array];
                [dead addObject:k];
                continue;
            }
            id v = d[k];
            if ([v isKindOfClass:[NSMutableArray class]]) {
                BOOL ch = NO;
                NSMutableArray *f = BTBProfileFilterEntryArray(v, &ch);
                if (f) { d[k] = f; (*hits)++; }
                else BTBProfileSweep(v, depth + 1, hits);
            } else if ([v isKindOfClass:[NSMutableDictionary class]] ||
                       [v isKindOfClass:[NSArray class]]) {
                BTBProfileSweep(v, depth + 1, hits);
            }
        }
        if (dead.count) {
            [d removeObjectsForKeys:dead];
            BTBLogEvent(@"[profile] 删除创作中心胶囊相关键：%@", [dead componentsJoinedByString:@","]);
        }
    } else if ([node isKindOfClass:[NSArray class]]) {
        for (id v in (NSArray *)node) {
            if ([v isKindOfClass:[NSMutableDictionary class]] || [v isKindOfClass:[NSArray class]])
                BTBProfileSweep(v, depth + 1, hits);
        }
    }
}

static NSMutableDictionary *BTBRewriteProfile(NSMutableDictionary *root) {
    BTBDelKeys(root, BTBProfileDeleteKeys());

    /* 只留三个入口：我的帖子 / 我的收藏 / 浏览历史；并去掉创作中心胶囊 */
    if (BTBSlimPersonal) {
        NSUInteger hits = 0;
        BTBProfileSweep(root, 0, &hits);
        BTBLogEvent(@"[profile] 入口白名单命中 %lu 个列表", (unsigned long)hits);
    }

    NSMutableDictionary *user = BTBDictAt(root, @"user", NO);
    if (user) [user removeObjectForKey:@"consume_info"];

    NSMutableDictionary *shake = BTBDictAt(root, @"user.shake_ad_switch", NO);
    if (shake) shake[@"is_show"] = @0;

    id grid = root[@"custom_grid"];
    if ([grid isKindOfClass:[NSMutableArray class]]) {
        NSSet *titles = [NSSet setWithArray:@[@"游戏大厅", @"预约管理", @"领话费", @"短故事"]];
        NSMutableArray *keep = [NSMutableArray array];
        for (id item in grid) {
            id title = [item isKindOfClass:[NSDictionary class]] ? item[@"title"] : nil;
            if ([title isKindOfClass:[NSString class]] && [titles containsObject:title]) continue;
            [keep addObject:item];
        }
        root[@"custom_grid"] = keep;
    }

    id zones = root[@"zone_info"];
    if ([zones isKindOfClass:[NSMutableArray class]]) {
        NSSet *badTypes = [NSSet setWithArray:@[@"commerce", @"banner", @"game"]];
        NSMutableArray *keepZones = [NSMutableArray array];
        for (id zone in zones) {
            if (![zone isKindOfClass:[NSDictionary class]]) { [keepZones addObject:zone]; continue; }
            id cf = zone[@"common_func"];
            if ([cf isKindOfClass:[NSMutableDictionary class]]) {
                id list = cf[@"common_func_noraml"];
                if ([list isKindOfClass:[NSMutableArray class]]) {
                    NSMutableArray *nl = [NSMutableArray array];
                    for (id f in list) {
                        id name = [f isKindOfClass:[NSDictionary class]] ? f[@"name"] : nil;
                        if ([name isEqual:@"创建智能体"]) continue;
                        [nl addObject:f];
                    }
                    cf[@"common_func_noraml"] = nl;
                }
            }
            id type = zone[@"type"];
            if ([type isKindOfClass:[NSString class]] && [badTypes containsObject:type]) continue;
            [keepZones addObject:zone];
        }
        root[@"zone_info"] = keepZones;
    }
    return root;
}

/* ---------------- 其它小接口 ---------------- */

static NSMutableDictionary *BTBRewriteForumGuide(NSMutableDictionary *root) {
    [root removeObjectForKey:@"hot_search"];
    return root;
}

static NSMutableDictionary *BTBRewriteFrsBottom(NSMutableDictionary *root) {
    [root removeObjectForKey:@"card_activity"];
    return root;
}

static NSMutableDictionary *BTBRewriteSidebar(NSMutableDictionary *root) {
    BTBDelKeys(root, @[@"game_center", @"tools", @"task_list", @"vip_banner"]);
    return root;
}

/* ---------------- 统一入口 ---------------- */

static NSData *BTBRewriteJSON(BTBRule rule, NSData *body) {
    NSMutableDictionary *root = BTBJSONDecodeDict(body);
    if (!root) return nil;

    switch (rule) {
        case BTBRuleSyncConfig:  root = BTBRewriteSync(root);      break;
        case BTBRuleProfile:     root = BTBRewriteProfile(root);   break;
        case BTBRuleForumGuide:  root = BTBRewriteForumGuide(root);break;
        case BTBRuleFrsBottom:   root = BTBRewriteFrsBottom(root); break;
        case BTBRuleSidebarHome: root = BTBRewriteSidebar(root);   break;
        default: return nil;
    }
    return BTBJSONEncode(root);
}

static BOOL BTBProtoKindForRule(BTBRule rule, btb_proto_kind *out) {
    switch (rule) {
        case BTBRuleProtoFrsPage:      *out = BTB_PROTO_FRS_PAGE;      return YES;
        case BTBRuleProtoGetFeedAd:    *out = BTB_PROTO_GET_FEED_AD;   return YES;
        case BTBRuleProtoAdBid:        *out = BTB_PROTO_AD_BID;        return YES;
        case BTBRuleProtoPbPageOld:    *out = BTB_PROTO_PB_PAGE_OLD;   return YES;
        case BTBRuleProtoPbPageList:   *out = BTB_PROTO_PB_PAGE_LIST;  return YES;
        case BTBRuleProtoPersonalized: *out = BTB_PROTO_PERSONALIZED;  return YES;
        case BTBRuleProtoThreadList:   *out = BTB_PROTO_THREAD_LIST;   return YES;
        case BTBRuleProtoGeneralTab:   *out = BTB_PROTO_GENERAL_TAB;   return YES;
        default: return NO;
    }
}

static NSData *BTBRewriteProto(BTBRule rule, NSData *body) {
    btb_proto_kind kind;
    if (!BTBProtoKindForRule(rule, &kind)) return nil;

    btb_opts opts;
    opts.filter_video_thread = BTBFilterVideoThread ? 1 : 0;

    pb_buf out;
    pb_buf_init(&out);
    int rc = btb_proto_rewrite(kind, body.bytes, body.length, &opts, &out);
    if (rc != 0) {
        pb_buf_free(&out);
        BTBLogEvent(@"[proto] %ld 类型不符，原样放行 %luB", (long)rule,
               (unsigned long)body.length);
        return nil;
    }
    NSData *result = [NSData dataWithBytes:out.p length:out.len];
    pb_buf_free(&out);
    BTBLogEvent(@"[proto] rule=%ld %luB -> %luB", (long)rule,
           (unsigned long)body.length, (unsigned long)result.length);
    return result;
}

#pragma mark - profile 数字抓取（「关注/粉丝/吧」的真实来源）

NSString *const BTBProfileCountsReadyNotification = @"BTBProfileCountsReady";
static NSMutableDictionary *gBTBProfCounts = nil;

NSDictionary *BTBProfileCountsCached(void) {
    @synchronized([NSNotificationCenter class]) {
        return gBTBProfCounts ? [gBTBProfCounts copy] : nil;
    }
}

void BTBProfileCountsMerge(NSDictionary *d) {
    if (!d.count) return;
    @synchronized([NSNotificationCenter class]) {
        if (!gBTBProfCounts) gBTBProfCounts = [NSMutableDictionary dictionary];
        [gBTBProfCounts addEntriesFromDictionary:d];
    }
    BTBLogAlways(@"[prof] 本地模型补充数字：%@", d);
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    NSNotification *note = [NSNotification notificationWithName:BTBProfileCountsReadyNotification object:nil];
    [nc performSelectorOnMainThread:@selector(postNotification:) withObject:note waitUntilDone:NO];
}

static int BTBProfKeyKind(NSString *low) {
    if ([low rangeOfString:@"fans"].location != NSNotFound) return 2;
    if ([low rangeOfString:@"forum"].location != NSNotFound) return 3;
    if ([low rangeOfString:@"follow"].location != NSNotFound ||
        [low rangeOfString:@"concern"].location != NSNotFound) return 1;
    return 0;
}

static void BTBProfWalkJSON(id node, int depth, NSMutableDictionary *out, NSMutableArray *trace) {
    if (!node || depth > 6) return;
    if ([node isKindOfClass:[NSDictionary class]]) {
        for (NSString *k in (NSDictionary *)node) {
            id v = [(NSDictionary *)node objectForKey:k];
            if ([v isKindOfClass:[NSNumber class]]) {
                int kind = BTBProfKeyKind(k.lowercaseString);
                if (kind) {
                    NSString *key = kind == 1 ? @"follow" : (kind == 2 ? @"fans" : @"forum");
                    if (!out[key]) {
                        out[key] = [NSString stringWithFormat:@"%lld", [(NSNumber *)v longLongValue]];
                        [trace addObject:[NSString stringWithFormat:@"%@=%@", k, v]];
                    }
                }
            } else {
                BTBProfWalkJSON(v, depth + 1, out, trace);
            }
        }
    } else if ([node isKindOfClass:[NSArray class]]) {
        for (id v in (NSArray *)node) BTBProfWalkJSON(v, depth + 1, out, trace);
    }
}

static void BTBProfileCapture(NSData *body) {
    if (!body.length) return;
    id root = nil;
    @try {
        root = [NSJSONSerialization JSONObjectWithData:body options:0 error:NULL];
    } @catch (NSException *e) { root = nil; }
    if (!root) { BTBLogEvent(@"[prof] profile 响应不是 JSON，抓不到数字"); return; }
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    NSMutableArray *trace = [NSMutableArray array];
    BTBProfWalkJSON(root, 0, found, trace);
    if (!found.count) {
        BTBLogEvent(@"[prof] profile JSON 里没找到关注/粉丝/吧数字");
        return;
    }
    @synchronized([NSNotificationCenter class]) {
        if (!gBTBProfCounts) gBTBProfCounts = [NSMutableDictionary dictionary];
        [gBTBProfCounts addEntriesFromDictionary:found];
    }
    BTBLogAlways(@"[prof] 抓到数字：%@ %@", found, trace.count ? [trace componentsJoinedByString:@","] : @"");
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    NSNotification *note = [NSNotification notificationWithName:BTBProfileCountsReadyNotification object:nil];
    [nc performSelectorOnMainThread:@selector(postNotification:) withObject:note waitUntilDone:NO];
}

NSData *BTBRewriteBodyForRule(BTBRule rule, NSData *body, NSURL *url) {
    if (rule == BTBRuleNone || body.length == 0) return nil;
    if (rule == BTBRuleProfile) BTBProfileCapture(body);
    switch (rule) {
        case BTBRuleSyncConfig:
        case BTBRuleProfile:
        case BTBRuleForumGuide:
        case BTBRuleFrsBottom:
        case BTBRuleSidebarHome: {
            NSData *r = BTBRewriteJSON(rule, body);
            if (r) BTBLogEvent(@"[json] rule=%ld %luB -> %luB  %@", (long)rule,
                          (unsigned long)body.length, (unsigned long)r.length, url.path);
            return r;
        }
        case BTBRuleProtoFrsPage:
        case BTBRuleProtoGetFeedAd:
        case BTBRuleProtoAdBid:
        case BTBRuleProtoPbPageOld:
        case BTBRuleProtoPbPageList:
        case BTBRuleProtoPersonalized:
        case BTBRuleProtoThreadList:
        case BTBRuleProtoGeneralTab:
            return BTBRewriteProto(rule, body);
        default:
            return nil;
    }
}
