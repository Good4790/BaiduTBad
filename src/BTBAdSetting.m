/*
 * BTBAdSetting.m —— 把「设置 → 广告设置」里的两个去广告开关全部变成已开启、且不再弹「立即开通」
 *
 * 贴吧 12.0.3 的广告设置页是原生 UITableView（真机日志已确认）：
 *   cell 类型 = TBCCloseADSettingAutoCell / TBCCloseADSettingCell / TBCCloseDSPADSettingCell
 *   文案 = 超级会员去广告（TBCVipCloseADItem）/ 程序化广告屏蔽
 *   状态源 = TBCPersonalInfoManager -isCurrentUserCloseAD / -configIsCurrentUserCloseAD: / -isCloseADOpened
 *
 * 做法：
 *  1) 状态源直接钉成 YES（宿主自己的去广告逻辑随之全部生效，比我们逐个广告位拦更彻底）；
 *  2) 两个 cell 的开关渲染后强制拨到 ON，并把「立即开通 / vip」字样与开通弹窗干掉；
 *  3) 点这一行不再跳超级会员页，直接当开关用。
 */
#import "BTBCommon.h"
#import <objc/runtime.h>
#import <UIKit/UIKit.h>

typedef BOOL (*BTBAdBoolFn)(id, SEL);
typedef void (*BTBAdVoidBoolFn)(id, SEL, BOOL);
typedef void (*BTBAdVoidIdFn)(id, SEL, id);
typedef void (*BTBAdVoidIdIdFn)(id, SEL, id, id);
typedef id (*BTBAdIdFn)(id, SEL);

static BTBAdBoolFn gOrigIsCloseAD = NULL;
static BTBAdBoolFn gOrigIsCloseADOpened = NULL;
static BTBAdVoidBoolFn gOrigConfigCloseAD = NULL;
static BTBAdVoidIdFn gOrigCloseADCellSetObject = NULL;
static BTBAdVoidIdFn gOrigCloseADCellSwitchPressed = NULL;
static BTBAdVoidIdFn gOrigDSPCellSetObject = NULL;
static BTBAdVoidIdFn gOrigAutoCellSetObject = NULL;
static BTBAdVoidIdIdFn gOrigDidSelect = NULL;

#pragma mark - 开关状态（可开可关，默认开）

static NSString *const kBTBCloseADKey = @"BTBCloseADOn";

BOOL BTBCloseADOn(void) {
    id v = [[NSUserDefaults standardUserDefaults] objectForKey:kBTBCloseADKey];
    return v ? [v boolValue] : YES;
}

void BTBSetCloseADOn(BOOL on) {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:kBTBCloseADKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    BTBLogAlways(@"[ad] 超级会员去广告 = %@（已持久化）", on ? @"开" : @"关");
}

/* 关掉这个开关时，广告类请求整条放行（不再改写、不再拦截），真正做到能开能关 */
BOOL BTBCloseADRuleAllowed(BTBRule rule) {
    if (BTBCloseADOn()) return YES;
    switch (rule) {
        case BTBRuleProtoFrsPage:
        case BTBRuleProtoGetFeedAd:
        case BTBRuleProtoAdBid:
        case BTBRuleProtoPbPageOld:
        case BTBRuleProtoPbPageList:
        case BTBRuleProtoPersonalized:
        case BTBRuleProtoThreadList:
        case BTBRuleProtoGeneralTab:
        case BTBRuleFrsBottom:
        case BTBRuleSidebarHome:
        case BTBRuleBlockJSON:
        case BTBRuleBlockHost:
            return NO;
        default:
            return YES;
    }
}

#pragma mark - 小工具

static BOOL BTBAdResponds(id o, NSString *sel) {
    return o && [o respondsToSelector:NSSelectorFromString(sel)];
}

static id BTBAdValue(id o, NSString *key) {
    if (!BTBAdResponds(o, key)) return nil;
    @try { return [o valueForKey:key]; } @catch (NSException *e) { return nil; }
}

static void BTBAdSetBool(id o, NSString *key, BOOL v) {
    if (!BTBAdResponds(o, key)) return;
    @try { [o setValue:@(v) forKey:key]; } @catch (NSException *e) { }
}

/* 在 cell 里找 UISwitch（限深，避免大页面遍历） */
static UISwitch *BTBAdFindSwitch(UIView *v, int depth) {
    if (!v || depth > 8) return nil;
    if ([v isKindOfClass:[UISwitch class]]) return (UISwitch *)v;
    for (UIView *s in v.subviews) {
        UISwitch *r = BTBAdFindSwitch(s, depth + 1);
        if (r) return r;
    }
    return nil;
}

static NSString *BTBAdTextOf(UIView *v) {
    if ([v isKindOfClass:[UILabel class]]) return ((UILabel *)v).text;
    if ([v isKindOfClass:[UIButton class]]) {
        UIButton *b = (UIButton *)v;
        NSString *t = [b titleForState:UIControlStateNormal];
        if (!t.length) t = b.titleLabel.text;
        return t;
    }
    return nil;
}

/* 把「立即开通 / 开通超级会员」这类引导文字藏起来（只针对本页 cell，深度限制） */
static int BTBAdTrimPrompts(UIView *v, int depth) {
    if (!v || depth > 8) return 0;
    int n = 0;
    NSString *t = BTBAdTextOf(v);
    if (t.length && ([t containsString:@"开通"] || [t containsString:@"立即"])) {
        if (!v.hidden) { v.hidden = YES; n++; }
    }
    for (UIView *s in v.subviews) n += BTBAdTrimPrompts(s, depth + 1);
    return n;
}

static void BTBAdForceOn(UIView *cell, NSString *tag) {
    if (!cell) return;
    UISwitch *sw = BTBAdFindSwitch(cell, 0);
    if (!sw) sw = (UISwitch *)BTBAdValue(cell, @"switchBtn");
    BOOL want = BTBCloseADOn();
    if ([sw isKindOfClass:[UISwitch class]] && sw.isOn != want) {
        [sw setOn:want animated:NO];
    }
    /* 模型层（字段名已从 dump 确认：TBCVipCloseADItem.closeAdIsOpen） */
    id model = BTBAdValue(cell, @"closeModel");
    if (model) {
        BTBAdSetBool(model, @"closeAdIsOpen", want);
        BTBAdSetBool(model, @"closeAdVipClose", NO);   /* 这一位是"需要开通会员"的意思，压掉 */
    }
    int trimmed = BTBAdTrimPrompts(cell, 0);
    UILabel *vip = (UILabel *)BTBAdValue(cell, @"vipLabel");
    if ([vip isKindOfClass:[UILabel class]] && !vip.hidden) { vip.hidden = YES; trimmed++; }

    BTBLogAlways(@"[ad] %@：开关=%@ 模型=%@ 藏开通字样=%d",
                 tag,
                 [sw isKindOfClass:[UISwitch class]] ? (sw.isOn ? @"ON" : @"OFF") : @"无UISwitch",
                 model ? NSStringFromClass([model class]) : @"无",
                 trimmed);
}

/* 宿主状态源：一律 YES */
static BOOL BTBAd_isCurrentUserCloseAD(id self, SEL _cmd) {
    return BTBCloseADOn();
}

static BOOL BTBAd_isCloseADOpened(id self, SEL _cmd) {
    return YES;
}

static void BTBAd_configIsCurrentUserCloseAD(id self, SEL _cmd, BOOL v) {
    /* 宿主这一路会去打会员接口、没开通就弹"立即开通"。我们只认「打开」，
     * 「关闭」只由用户拨开关（BTBAd_closeADCellSwitchPressed）来决定。 */
    if (v) BTBSetCloseADOn(YES);
    (void)gOrigConfigCloseAD;
}

static void BTBAd_closeADCellSetObject(id self, SEL _cmd, id obj) {
    if (gOrigCloseADCellSetObject) gOrigCloseADCellSetObject(self, _cmd, obj);
    @try {
        BTBAdSetBool(obj, @"closeAdIsOpen", BTBCloseADOn());
        BTBAdSetBool(obj, @"closeAdVipClose", NO);
        BTBAdForceOn((UIView *)self, @"超级会员去广告");
    } @catch (NSException *e) { }
}

/* 点开关：保持 ON、写入状态源，不再走"没开会员→弹开通"的老路 */
static void BTBAd_closeADCellSwitchPressed(id self, SEL _cmd, id sender) {
    UISwitch *sw = [sender isKindOfClass:[UISwitch class]] ? (UISwitch *)sender : nil;
    if (!sw) sw = BTBAdFindSwitch((UIView *)self, 0);
    BOOL want = sw ? sw.isOn : !BTBCloseADOn();   /* 用户刚拨完，sw.isOn 就是新状态 */
    BTBSetCloseADOn(want);
    id model = BTBAdValue(self, @"closeModel");
    BTBAdSetBool(model, @"closeAdIsOpen", want);
    BTBAdSetBool(model, @"closeAdVipClose", NO);
    BTBAdTrimPrompts((UIView *)self, 0);
    BTBLogAlways(@"[ad] 用户拨动开关：%@（开关=%@）", want ? @"开" : @"关",
                 sw ? (sw.isOn ? @"ON" : @"OFF") : @"无");
    (void)gOrigCloseADCellSwitchPressed;   /* 不调原实现：它会弹"开通超级会员" */
}

static void BTBAd_autoCellSetObject(id self, SEL _cmd, id obj) {
    if (gOrigAutoCellSetObject) gOrigAutoCellSetObject(self, _cmd, obj);
    @try {
        BTBAdSetBool(obj, @"closeAdIsOpen", BTBCloseADOn());
        BTBAdSetBool(obj, @"closeAdVipClose", NO);
        BTBAdForceOn((UIView *)self, @"超级会员去广告(auto)");
    } @catch (NSException *e) { }
}

/* closeModelFail 是无参的失败回调，多半就是弹"开通"的地方 —— 直接当开关用 */
static void BTBAd_closeModelFail(id self, SEL _cmd) {
    @try { BTBAdForceOn((UIView *)self, @"超级会员去广告(失败回调)"); } @catch (NSException *e) { }
}

static void BTBAd_dspCellSetObject(id self, SEL _cmd, id obj) {
    if (gOrigDSPCellSetObject) gOrigDSPCellSetObject(self, _cmd, obj);
    @try {
        /* 程序化广告屏蔽：字段名先按候选白名单试探，探不到就只动 UI 开关 + 记日志 */
        for (NSString *k in @[@"isOpen", @"open", @"on", @"checked", @"closeAdIsOpen", @"dspClose", @"closeDsp", @"switchOn", @"value"]) {
            BTBAdSetBool(obj, k, YES);
        }
        BTBAdSetBool(self, @"isOpen", YES);
        BTBAdForceOn((UIView *)self, @"程序化广告屏蔽");
        BTBLogAlways(@"[ad] 程序化广告屏蔽 对象=%@", obj ? NSStringFromClass([obj class]) : @"无");
    } @catch (NSException *e) { }
}

/* 整行点击：如果是"超级会员去广告"这一行，不跳会员中心，直接开开关 */
static void BTBAd_didSelectObject(id self, SEL _cmd, id obj, id indexPath) {
    NSString *cls = obj ? NSStringFromClass([obj class]) : @"";
    NSString *title = nil;
    for (NSString *k in @[@"title", @"name", @"text"]) {
        id t = BTBAdValue(obj, k);
        if ([t isKindOfClass:[NSString class]] && ((NSString *)t).length) { title = t; break; }
    }
    BOOL isVipRow = ([cls containsString:@"VipCloseAD"] ||
                     (title && [title containsString:@"超级会员"]));
    if (isVipRow) {
        BTBLogAlways(@"[ad] 点击「%@」行（%@），改为直接拨开关", title ?: @"超级会员去广告", cls);
        BTBSetCloseADOn(!BTBCloseADOn());
        /* 把页面上这一行的开关按新状态同步 */
        if ([self respondsToSelector:NSSelectorFromString(@"tableView")]) {
            UITableView *tv = (UITableView *)BTBAdValue(self, @"tableView");
            if ([tv isKindOfClass:[UITableView class]]) {
                for (UITableViewCell *c in tv.visibleCells) {
                    if ([c isKindOfClass:NSClassFromString(@"TBCCloseADSettingCell")] ||
                        [c isKindOfClass:NSClassFromString(@"TBCCloseADSettingAutoCell")]) {
                        BTBAdForceOn(c, @"超级会员去广告(整行)");
                    }
                }
            }
        }
        return;
    }
    if (gOrigDidSelect) gOrigDidSelect(self, _cmd, obj, indexPath);
}

#pragma mark - 钩子安装

static void BTBAdReplace(Class cls, SEL sel, IMP imp) {
    if (!cls || !sel) return;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) { BTBLogAlways(@"[ad] 缺方法 %@ - %@", NSStringFromClass(cls), NSStringFromSelector(sel)); return; }
    class_replaceMethod(cls, sel, imp, method_getTypeEncoding(m));
}

void BTBInstallAdSettingHooks(void) {
    Class cell = NSClassFromString(@"TBCCloseADSettingCell");
    Class autoCell = NSClassFromString(@"TBCCloseADSettingAutoCell");
    Class dspCell = NSClassFromString(@"TBCCloseDSPADSettingCell");
    Class vc = NSClassFromString(@"TBCAdSettingViewController");
    Class mgr = NSClassFromString(@"TBCPersonalInfoManager");

    if (mgr) {
        Method m;
        m = class_getInstanceMethod(mgr, NSSelectorFromString(@"isCurrentUserCloseAD"));
        if (m) { gOrigIsCloseAD = (BTBAdBoolFn)method_getImplementation(m); BTBAdReplace(mgr, NSSelectorFromString(@"isCurrentUserCloseAD"), (IMP)BTBAd_isCurrentUserCloseAD); }
        m = class_getInstanceMethod(mgr, NSSelectorFromString(@"isCloseADOpened"));
        if (m) { gOrigIsCloseADOpened = (BTBAdBoolFn)method_getImplementation(m); BTBAdReplace(mgr, NSSelectorFromString(@"isCloseADOpened"), (IMP)BTBAd_isCloseADOpened); }
        m = class_getInstanceMethod(mgr, NSSelectorFromString(@"configIsCurrentUserCloseAD:"));
        if (m) { gOrigConfigCloseAD = (BTBAdVoidBoolFn)method_getImplementation(m); BTBAdReplace(mgr, NSSelectorFromString(@"configIsCurrentUserCloseAD:"), (IMP)BTBAd_configIsCurrentUserCloseAD); }
    }

    if (cell) {
        Method m = class_getInstanceMethod(cell, NSSelectorFromString(@"setObject:"));
        if (m) { gOrigCloseADCellSetObject = (BTBAdVoidIdFn)method_getImplementation(m); BTBAdReplace(cell, NSSelectorFromString(@"setObject:"), (IMP)BTBAd_closeADCellSetObject); }
        m = class_getInstanceMethod(cell, NSSelectorFromString(@"switchBtnPressed:"));
        if (m) { gOrigCloseADCellSwitchPressed = (BTBAdVoidIdFn)method_getImplementation(m); BTBAdReplace(cell, NSSelectorFromString(@"switchBtnPressed:"), (IMP)BTBAd_closeADCellSwitchPressed); }
        /* 网络失败分支就是弹"开通"提示的地方，压掉 */
        m = class_getInstanceMethod(cell, NSSelectorFromString(@"closeModelFail"));
        if (m) BTBAdReplace(cell, NSSelectorFromString(@"closeModelFail"), (IMP)BTBAd_closeModelFail);
    }
    if (autoCell) {
        Method m = class_getInstanceMethod(autoCell, NSSelectorFromString(@"setObject:"));
        if (m) { gOrigAutoCellSetObject = (BTBAdVoidIdFn)method_getImplementation(m); BTBAdReplace(autoCell, NSSelectorFromString(@"setObject:"), (IMP)BTBAd_autoCellSetObject); }
    }
    if (dspCell) {
        Method m = class_getInstanceMethod(dspCell, NSSelectorFromString(@"setObject:"));
        if (m) { gOrigDSPCellSetObject = (BTBAdVoidIdFn)method_getImplementation(m); BTBAdReplace(dspCell, NSSelectorFromString(@"setObject:"), (IMP)BTBAd_dspCellSetObject); }
    }
    if (vc) {
        Method m = class_getInstanceMethod(vc, NSSelectorFromString(@"didSelectObject:atIndexPath:"));
        if (m) { gOrigDidSelect = (BTBAdVoidIdIdFn)method_getImplementation(m); BTBAdReplace(vc, NSSelectorFromString(@"didSelectObject:atIndexPath:"), (IMP)BTBAd_didSelectObject); }
    }
    BTBLogAlways(@"[ad] 广告设置钩子：状态源=%@ cell=%@ autoCell=%@ dsp=%@ vc=%@",
                 mgr ? @"有" : @"无", cell ? @"有" : @"无", autoCell ? @"有" : @"无",
                 dspCell ? @"有" : @"无", vc ? @"有" : @"无");
}
