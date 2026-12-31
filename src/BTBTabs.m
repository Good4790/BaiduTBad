/*
 * BTBTabs.m —— 去掉底栏「视频」Tab，并让剩下的 Tab 重新平均排版
 *
 * 宿主结构：TBCTabBarController 是 UITabBarController 子类（自带 TBCTabBar 背景层），
 * 底栏项集合就是 viewControllers。去掉一项后 UITabBar 会自动等分，但宿主的
 * 自定义底栏（TBCTabBar / myTabBtn / Lottie 图标）是手动布局的，需要主动触发一次重排，
 * 否则会留下空位或图标错位。
 */
#import "BTBCommon.h"
#import <objc/runtime.h>
#import <objc/message.h>
#import <UIKit/UIKit.h>

BOOL BTBHideVideoTab = YES;

static IMP gBTBTabOrigSetVCs = NULL;
static IMP gBTBTabOrigViewDidLoad = NULL;
static IMP gBTBTabOrigViewDidLayout = NULL;
static BOOL gBTBTabNotTabBarLogged = NO;

#pragma mark - 判定与过滤

static NSString *BTBTabTextOfVC(UIViewController *vc) {
    NSString *t = nil;
    @try { t = vc.tabBarItem.title; } @catch (NSException *e) { t = nil; }
    if (![t isKindOfClass:[NSString class]] || t.length == 0) {
        @try { t = vc.title; } @catch (NSException *e) { t = nil; }
    }
    return [t isKindOfClass:[NSString class]] ? t : nil;
}

static BOOL BTBTabVCIsVideo(UIViewController *vc) {
    if (![vc isKindOfClass:[UIViewController class]]) return NO;
    NSString *cn = NSStringFromClass([vc class]);
    if ([cn rangeOfString:@"Video"].location != NSNotFound) return YES;
    NSString *t = BTBTabTextOfVC(vc);
    if (t && [t rangeOfString:@"视频"].location != NSNotFound) return YES;
    return NO;
}

static NSArray *BTBTabFilteredVCs(NSArray *vcs) {
    if (!BTBHideVideoTab) return vcs;
    if (![vcs isKindOfClass:[NSArray class]] || vcs.count < 2) return vcs;

    NSMutableArray *out = [NSMutableArray arrayWithCapacity:vcs.count];
    BOOL changed = NO;
    for (id vc in vcs) {
        if (BTBTabVCIsVideo(vc)) {
            changed = YES;
            BTBLogEvent(@"[tab] 移除底栏项：%@", NSStringFromClass([vc class]));
            continue;
        }
        [out addObject:vc];
    }
    return changed ? out : vcs;
}

#pragma mark - 应用

static void BTBTabApply(id tb) {
    if (!BTBHideVideoTab || !tb) return;
    if (![tb respondsToSelector:@selector(viewControllers)] ||
        ![tb respondsToSelector:@selector(setViewControllers:animated:)]) {
        if (!gBTBTabNotTabBarLogged) {
            gBTBTabNotTabBarLogged = YES;
            BTBLogAlways(@"[tab] 宿主底栏不是 UITabBarController 结构，跳过（%@）",
                         NSStringFromClass([tb class]));
        }
        return;
    }

    NSArray *cur = ((NSArray *(*)(id, SEL))objc_msgSend)(tb, @selector(viewControllers));
    if (![cur isKindOfClass:[NSArray class]] || cur.count == 0) return;

    BOOL hasVideo = NO;
    for (id vc in cur) { if (BTBTabVCIsVideo(vc)) { hasVideo = YES; break; } }
    if (!hasVideo) return;

    NSUInteger sel = 0;
    if ([tb respondsToSelector:@selector(selectedIndex)]) {
        sel = ((NSUInteger(*)(id, SEL))objc_msgSend)(tb, @selector(selectedIndex));
    }
    id selVC = (sel < cur.count) ? [cur objectAtIndex:sel] : nil;

    NSArray *nv = BTBTabFilteredVCs(cur);
    if (nv.count == 0) return;

    ((void(*)(id, SEL, NSArray *, BOOL))objc_msgSend)(tb, @selector(setViewControllers:animated:), nv, NO);

    NSUInteger newSel = 0;
    if (selVC) {
        NSUInteger idx = [nv indexOfObjectIdenticalTo:selVC];
        if (idx != NSNotFound) newSel = idx;
    }
    if ([tb respondsToSelector:@selector(setSelectedIndex:)]) {
        ((void(*)(id, SEL, NSUInteger))objc_msgSend)(tb, @selector(setSelectedIndex:), newSel);
    }

    /* 让宿主的自定义底栏重新排版 */
    NSArray *relayout = @[@"layoutTabBarUI", @"relayoutAllTabsVC", @"layoutTabbar",
                          @"layoutFirstTabVC", @"layoutBadge"];
    for (NSString *name in relayout) {
        SEL s = NSSelectorFromString(name);
        if ([tb respondsToSelector:s]) {
            @try { ((void(*)(id, SEL))objc_msgSend)(tb, s); } @catch (NSException *e) {}
        }
    }
    @try {
        UITabBar *bar = ((UITabBar *(*)(id, SEL))objc_msgSend)(tb, @selector(tabBar));
        [bar setNeedsLayout];
        [bar layoutIfNeeded];
    } @catch (NSException *e) {}

    BTBLogEvent(@"[tab] 底栏重排完成：%lu -> %lu 项（选中 %lu）",
                (unsigned long)cur.count, (unsigned long)nv.count, (unsigned long)newSel);
}

#pragma mark - 钩子

static void btb_tab_setVCs(id self, SEL _cmd, NSArray *vcs, BOOL animated) {
    NSArray *nv = BTBTabFilteredVCs(vcs);
    if (!gBTBTabOrigSetVCs) return;
    ((void(*)(id, SEL, NSArray *, BOOL))gBTBTabOrigSetVCs)(self, _cmd, nv, animated);
}

static void btb_tab_viewDidLoad(id self, SEL _cmd) {
    if (gBTBTabOrigViewDidLoad) ((void(*)(id, SEL))gBTBTabOrigViewDidLoad)(self, _cmd);
    BTBTabApply(self);
}

static void btb_tab_viewDidLayoutSubviews(id self, SEL _cmd) {
    if (gBTBTabOrigViewDidLayout) ((void(*)(id, SEL))gBTBTabOrigViewDidLayout)(self, _cmd);
    BTBTabApply(self);
}

/* 注意：若方法是从父类继承来的，method_setImplementation 会改到父类（全局生效），
   所以先尝试 class_addMethod 在本类上新增覆盖；只有本类已实现时才替换。 */
static BOOL BTBTabReplace(Class cls, SEL sel, IMP imp, IMP *outOrig) {
    if (!cls) return NO;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NO;
    if (outOrig) *outOrig = method_getImplementation(m);
    if (!class_addMethod(cls, sel, imp, method_getTypeEncoding(m))) {
        method_setImplementation(m, imp);
    }
    return YES;
}

void BTBInstallTabHooks(void) {
    Class cls = NSClassFromString(@"TBCTabBarController");
    if (!cls) {
        BTBLogAlways(@"[tab] 未找到 TBCTabBarController，跳过底栏改造");
        return;
    }
    BOOL a = BTBTabReplace(cls, @selector(setViewControllers:animated:),
                           (IMP)btb_tab_setVCs, &gBTBTabOrigSetVCs);
    BOOL b = BTBTabReplace(cls, @selector(viewDidLoad),
                           (IMP)btb_tab_viewDidLoad, &gBTBTabOrigViewDidLoad);
    BOOL c = BTBTabReplace(cls, @selector(viewDidLayoutSubviews),
                           (IMP)btb_tab_viewDidLayoutSubviews, &gBTBTabOrigViewDidLayout);
    BTBLogAlways(@"[tab] 钩子安装 setVCs=%d viewDidLoad=%d layout=%d", a, b, c);
}
